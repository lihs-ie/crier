# メッセージ送信ユースケース

## 概要

`Queued` 状態の Message を取り出し、外部プロバイダ API を呼び出して送信を実行する内部ユースケース。
試行結果は `RecordAttempt(attempt)` コマンドで Message 集約に反映され、`DeliveryStatus.afterAttempt` で算出された次状態に遷移する。
次状態は試行結果と試行回数・retryPolicy から決まり、`Sent` (成功) / `TransientlyFailed` (一過性失敗) / `Failed` (永続失敗) / `Exhausted` (リトライ上限到達) のいずれかとなる。

## Bounded Context

Delivery BC (`../bounded-contexts/delivery/`)。チャネル別 dispatcher (email/sms/push/thirdparty) が実行。

## 主アクター

チャネル別 dispatcher (email-dispatcher / sms-dispatcher / push-dispatcher / thirdparty-dispatcher のいずれか、ADR-001 参照)。
内部 (個別 Message の配送実行) ユースケース。

## トリガー

Pub/Sub `channel.email` / `channel.sms` / `channel.push` / `channel.thirdparty` トピックの subscription 受信。
配送される message には `MessageEnqueued` event が含まれる。

> Outbox publisher は `domain-events` トピックの `MessageEnqueued` を、各 Message の `address.channel` に応じて `channel.{channel}` topic にルーティングする。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| event | キュー投入 event | MessageEnqueued | 1 | Pub/Sub message のペイロード |

### 入力検証ルール

- `event` は `MessageEnqueued` variant であること

## 前提条件 (Precondition)

- 対象 Message が EventStore に存在し、`status = Queued`
- 当該 dispatcher が対象 Message の `address.channel` を扱う対応チャネルであること

## 主シナリオ (Main Flow): 送信成功 (Sent)

### シーケンス図

```mermaid
sequenceDiagram
    participant Dispatcher as ChannelDispatcher
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Provider as ExternalProvider (SendGrid / Plivo / FCM / ...)
    participant Bus as EventBus

    Dispatcher->>Store: load(event.messageIdentifier)
    Store-->>Dispatcher: events[]
    Dispatcher->>Message: evolve(events) → state
    Note over Dispatcher,Message: state.status != Queued → 重複処理 (skip)

    Dispatcher->>Message: decide(StartDispatching, state)
    Message-->>Dispatcher: [MessageDispatchingStarted]
    Dispatcher->>Store: appends(messageIdentifier, events, expectedVersion)
    Dispatcher->>Bus: publishes(events)

    Dispatcher->>Provider: send(message.sender, message.address, message.content)
    Provider-->>Dispatcher: providerMessageIdentifier (成功)

    Dispatcher->>Dispatcher: DeliveryAttempt.success(attemptNumber, attemptedAt, providerMessage)
    Dispatcher->>Message: decide(RecordAttempt(attempt), state)
    Message-->>Dispatcher: [MessageAttemptRecorded(attempt, nextStatus=Sent)]
    Dispatcher->>Store: appends(...)
    Dispatcher->>Bus: publishes(...)
```

### 詳細ステップ

1. **ChannelDispatcher** が Pub/Sub message を受信
2. **ChannelDispatcher** が `MessageEventStore.load(event.messageIdentifier)` で events を取得
3. **ChannelDispatcher** が events を `evolve` で fold し、現在 state を復元
4. **ChannelDispatcher** が `state.status` を判定
   - `Queued` 以外 → 代替: **重複処理 / 状態不整合**
5. **ChannelDispatcher** が `Message.decide(StartDispatching, state)` を呼ぶ
   - 戻り値: `[MessageDispatchingStarted]`
6. **ChannelDispatcher** が `MessageEventStore.appends` で永続化、`EventBus.publishes` で発行
7. **ChannelDispatcher** が外部プロバイダ API を `message.sender` / `message.address` / `message.content` で呼び出す
   - 成功 (プロバイダが受領) → `providerMessageIdentifier` を取得 → 7 へ
   - 一過性エラー (HTTP 5xx, ネットワークタイムアウト等) → 代替: **一過性失敗 (TransientlyFailed)**
   - 永続エラー (HTTP 4xx の不正リクエスト等) → 代替: **永続失敗 (Failed)**
   - 配送不能 (プロバイダから即時 Bounce 通知) → 代替: **バウンス (Bounced)**
8. **ChannelDispatcher** が `DeliveryAttempt.success(attemptNumber=state.attempts.length+1, attemptedAt=now, providerMessage=providerMessageIdentifier)` を生成
9. **ChannelDispatcher** が `Message.decide(RecordAttempt(attempt), state)` を呼ぶ
   - 戻り値: `[MessageAttemptRecorded(attempt, nextStatus=Sent)]` (`DeliveryStatus.afterAttempt` で `Sent` を算出)
10. **ChannelDispatcher** が `MessageEventStore.appends` で永続化、`EventBus.publishes` で発行

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合

- **発生条件**: ステップ 4 で `state.status` が `Queued` 以外
- **動作**: 何もせず ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### 一過性失敗 (TransientlyFailed)

- **発生条件**: ステップ 7 で外部プロバイダ呼び出しが一過性エラー (HTTP 5xx、ネットワークタイムアウト等) を返却し、かつ `state.attempts.length + 1 < message.retryPolicy.maxAttempts`
- **動作**:
  1. `DeliveryAttempt.transientFailure(attemptNumber, attemptedAt, errorCode, errorMessage, nextRetryAt)` を生成
     - `nextRetryAt = message.retryPolicy.nextRetryAt(state.attempts.length+1, attemptedAt)`
  2. `Message.decide(RecordAttempt(attempt), state)` → `[MessageAttemptRecorded(attempt, nextStatus=TransientlyFailed)]`
  3. EventStore.appends + EventBus.publishes
- **結果**:
  - 発行イベント: `MessageDispatchingStarted` (ステップ 5 で発行済み) + `MessageAttemptRecorded(attempt, nextStatus=TransientlyFailed)`
  - 永続化: あり
  - status: `TransientlyFailed`
  - 後続: `MessageRetrier` Subscriber が当該 event を購読し、retry-message UC を起動する

### 永続失敗 (Failed)

- **発生条件**: ステップ 7 で外部プロバイダ呼び出しが永続エラー (HTTP 4xx の不正リクエスト、認証失敗等) を返却
- **動作**:
  1. `DeliveryAttempt.permanentFailure(attemptNumber, attemptedAt, errorCode, errorMessage)` を生成
  2. `Message.decide(RecordAttempt(attempt), state)` → `[MessageAttemptRecorded(attempt, nextStatus=Failed)]`
  3. EventStore.appends + EventBus.publishes
- **結果**:
  - 発行イベント: `MessageDispatchingStarted` + `MessageAttemptRecorded(attempt, nextStatus=Failed)`
  - 永続化: あり
  - status: `Failed` (終端)

### バウンス (Bounced)

- **発生条件**: ステップ 7 で外部プロバイダから即時 Bounce 通知を受領 (例: SMTP の `5xx Mailbox not found` 同期応答)
- **動作**:
  1. `Message.decide(MarkAsBounced(at=now), state)` → `[MessageBounced]`
     - 注: 非同期 webhook 経由の Bounced は本 UC では扱わない (別 UC: handle-provider-webhook で処理する)
  2. EventStore.appends + EventBus.publishes
- **結果**:
  - 発行イベント: `MessageDispatchingStarted` + `MessageBounced`
  - 永続化: あり
  - status: `Bounced` (終端)

> 注: 多くのプロバイダ (SendGrid 等) は Bounce を非同期 webhook で通知するため、本 UC のシナリオに該当するケースは限定的。基本は TransientlyFailed か Failed として扱われる。

### リトライ上限到達 (Exhausted)

- **発生条件**: ステップ 7 で外部プロバイダ呼び出しが一過性エラーを返却し、かつ `state.attempts.length + 1 >= message.retryPolicy.maxAttempts` (本試行が最終試行)
- **動作**:
  1. `DeliveryAttempt.transientFailure(attemptNumber, attemptedAt, errorCode, errorMessage, nextRetryAt=N/A)` を生成
     - 最終試行なので `nextRetryAt` は設定不要 (`isTransient=true` だが retry されない)
  2. `Message.decide(RecordAttempt(attempt), state)` → `[MessageAttemptRecorded(attempt, nextStatus=Exhausted)]`
     - `DeliveryStatus.afterAttempt` が `Exhausted` を返す (試行回数が maxAttempts に到達)
  3. EventStore.appends + EventBus.publishes
- **結果**:
  - 発行イベント: `MessageDispatchingStarted` + `MessageAttemptRecorded(attempt, nextStatus=Exhausted)`
  - 永続化: あり
  - status: `Exhausted` (終端)
  - 後続: `MessageRetrier` Subscriber は購読フィルタ (`nextStatus=TransientlyFailed`) によりこの event を受け取らないため、リトライは起動しない

## 事後条件 (Postcondition)

### 主シナリオ完了時 (Sent)

- Message が `Sent` 状態に遷移し永続化
- `MessageDispatchingStarted` および `MessageAttemptRecorded(attempt, nextStatus=Sent)` event が EventStore に append され EventBus で publish 済み
- 後続:
  - `DispatchCounterUpdater` が `succeeded` カウンターを更新
  - `CallerWebhookNotifier` が Caller の Webhook URL に送信完了通知
  - 配信確認 (Delivered / Read / Clicked / Bounced) は外部プロバイダの webhook で別 UC が処理する (本 UC 範囲外)

### 代替シナリオ (TransientlyFailed) 完了時

- Message が `TransientlyFailed` 状態に遷移し永続化
- `MessageRetrier` が後続で retry-message UC を起動

### 代替シナリオ (Failed / Bounced / Exhausted) 完了時

- Message が終端状態 (`Failed` / `Bounced` / `Exhausted`) に遷移し永続化
- `DispatchCounterUpdater` が `failed` カウンターを更新
- `CallerWebhookNotifier` が Caller の Webhook URL に失敗通知 (Failed / Exhausted の場合)
- `SuppressionListUpdater` が HardBounce 判定で SuppressionList に追加 (Bounced の場合)

### 代替シナリオ (重複処理) 完了時

- システム状態に変化なし

## 出力

なし (内部ユースケース、HTTP 応答なし)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 主集約。`StartDispatching` および `RecordAttempt` (および即時 Bounce 時の `MarkAsBounced`) を発行 | `decide` + `evolve` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | events 復元 + 状態遷移 event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |
| ProviderAdapter | (port、チャネル別) | `send` | 外部プロバイダ API 呼び出し |

## 発行ドメインイベント

### 主シナリオ (Sent)

- `MessageDispatchingStarted(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1)`
- `MessageAttemptRecorded(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1, attempt, nextStatus=Sent)`

### 代替シナリオ (TransientlyFailed / Failed / Exhausted)

- `MessageDispatchingStarted(...)`
- `MessageAttemptRecorded(..., attempt, nextStatus=TransientlyFailed | Failed | Exhausted)`

### 代替シナリオ (Bounced)

- `MessageDispatchingStarted(...)`
- `MessageBounced(...)`

### 購読する Subscriber

| Subscriber | MessageDispatchingStarted | MessageAttemptRecorded (Sent) | MessageAttemptRecorded (TransientlyFailed) | MessageAttemptRecorded (Failed/Exhausted) | MessageBounced |
| - | - | - | - | - | - |
| AuditLogger | ✓ | ✓ | ✓ | ✓ | ✓ |
| DispatchCounterUpdater | - | ✓ | - | ✓ | ✓ |
| CallerWebhookNotifier | - | - | - | ✓ | ✓ |
| MessageRetrier | - | - | ✓ | - | - |
| SuppressionListUpdater | - | - | - | - | ✓ (HardBounce 判定) |
| MessageEnqueuer | - | - | - | - | - |
| MessageCascadeCanceller | - | - | - | - | - |

## 関連仕様 (Specification)

本ユースケース範囲では `MessageReadyToSendSpec` の `status = Queued` 部分を満たすことを前提とする (前提条件で確認済み)。
試行結果から次状態を決定する責務は `DeliveryStatus.afterAttempt` 純粋関数に集約されており、本 UC はその結果を `RecordAttempt` 経由で集約に反映するだけで完結する。
