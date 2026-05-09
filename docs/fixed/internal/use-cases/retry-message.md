# メッセージリトライユースケース

## 概要

`TransientlyFailed` 状態の Message を、`RetryPolicy.nextRetryAt` で算出された時刻まで待機させたうえで再度キュー投入する内部ユースケース。
`MessageAttemptRecorded(nextStatus=TransientlyFailed)` を起点に `Retry` コマンドで `RetryScheduled` 状態へ遷移、Pub/Sub の ack 遅延で nextRetryAt まで待機後、`Enqueue` コマンドで `Queued` 状態へ戻す。

## Bounded Context

Delivery BC (`../bounded-contexts/delivery/`)。message-retry-schedule-subscriber が実行。

## 主アクター

- **MessageRetrier Subscriber** (Cloud Run / Cloud Functions): `Retry` コマンドの発行を担当
- **MessageEnqueuer Subscriber**: `MessageRetryScheduled` を購読し、ack 遅延後に `Enqueue` コマンドの発行を担当

> 内部 (リトライスケジュール) ユースケース。本 UC は 2 つの Subscriber を跨ぐが、`TransientlyFailed → Queued` の単一フローとして文書化する。

## トリガー

### フェーズ 1 トリガー
Pub/Sub `domain-events` トピックの subscription 受信 (MessageRetrier 側)。
購読対象 event は `MessageAttemptRecorded` (フィルタ `nextStatus = TransientlyFailed` のみ)。

### フェーズ 2 トリガー
Pub/Sub `domain-events` トピックの subscription 受信 (MessageEnqueuer 側)。
購読対象 event は `MessageRetryScheduled`。

## 入力

### フェーズ 1

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| event | 試行記録イベント | MessageAttemptRecorded | 1 | nextStatus = TransientlyFailed |

### フェーズ 2

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| event | リトライ予約イベント | MessageRetryScheduled | 1 | nextRetryAt を含む |

### 入力検証ルール

- フェーズ 1: `event.nextStatus = TransientlyFailed` であること
- フェーズ 2: `event` は `MessageRetryScheduled` variant であること

## 前提条件 (Precondition)

### フェーズ 1

- 対象 Message が EventStore に存在し、`status = TransientlyFailed`
- `state.attempts.length < state.retryPolicy.maxAttempts` (上限未到達。到達済みなら `Exhausted` であり本 UC は起動しない)

### フェーズ 2

- 対象 Message が EventStore に存在し、`status = RetryScheduled`

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    participant Retrier as MessageRetrier
    participant Enqueuer as MessageEnqueuer
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus
    participant PubSub as Pub/Sub

    Note over Retrier: フェーズ 1: Retry コマンド適用
    Retrier->>Store: load(event.messageIdentifier)
    Store-->>Retrier: events[]
    Retrier->>Message: evolve(events) → state
    Note over Retrier,Message: state.status != TransientlyFailed → 重複処理 (skip)

    Retrier->>Retrier: nextRetryAt = state.retryPolicy.nextRetryAt(state.attempts.length, lastAttemptAt)
    Retrier->>Message: decide(Retry(nextRetryAt), state)
    Message-->>Retrier: [MessageRetryScheduled(nextRetryAt)]
    Retrier->>Store: appends(messageIdentifier, events, expectedVersion)
    Retrier->>Bus: publishes(events)

    Bus->>PubSub: publish (domain-events topic)
    PubSub->>Enqueuer: deliver MessageRetryScheduled

    Note over Enqueuer: フェーズ 2: nextRetryAt 待機 + Enqueue
    Enqueuer->>Enqueuer: now < event.nextRetryAt → ackDeadline 延長 / nack
    Note over Enqueuer,PubSub: nextRetryAt 到達後に再配送
    PubSub->>Enqueuer: redeliver MessageRetryScheduled

    Enqueuer->>Store: load(event.messageIdentifier)
    Store-->>Enqueuer: events[]
    Enqueuer->>Message: evolve(events) → state
    Note over Enqueuer,Message: state.status != RetryScheduled → 重複処理 (skip)

    Enqueuer->>Message: decide(Enqueue, state)
    Message-->>Enqueuer: [MessageEnqueued]
    Enqueuer->>Store: appends(messageIdentifier, events, expectedVersion)
    Enqueuer->>Bus: publishes(events)
```

### 詳細ステップ

#### フェーズ 1: Retry コマンド適用 (MessageRetrier)

1. **MessageRetrier** が Pub/Sub message を受信し、`event.nextStatus = TransientlyFailed` を確認
2. **MessageRetrier** が `MessageEventStore.load(event.messageIdentifier)` で events を取得
3. **MessageRetrier** が events を `evolve` で fold し、現在 state を復元
4. **MessageRetrier** が `state.status` を判定
   - `TransientlyFailed` 以外 → 代替: **重複処理 / 状態不整合**
5. **MessageRetrier** が `lastAttemptAt = state.attempts.last().attemptedAt` を取得
6. **MessageRetrier** が `nextRetryAt = state.retryPolicy.nextRetryAt(state.attempts.length, lastAttemptAt)` を計算
7. **MessageRetrier** が `Message.decide(Retry(nextRetryAt), state)` を呼ぶ
   - 戻り値: `[MessageRetryScheduled(nextRetryAt)]`
8. **MessageRetrier** が `MessageEventStore.appends(messageIdentifier, events, expectedVersion=events.length)` で永続化
9. **MessageRetrier** が `EventBus.publishes(events)` で発行 → Outbox 経由で `domain-events` topic に publish

#### フェーズ 2: nextRetryAt 待機 + Enqueue (MessageEnqueuer)

10. **MessageEnqueuer** が Pub/Sub message (`MessageRetryScheduled`) を受信
11. **MessageEnqueuer** が `event.nextRetryAt` と現在時刻を比較
    - `now < event.nextRetryAt` → ackDeadline 延長または nack で再配送 (Pub/Sub の at-least-once delivery で再配送される)
    - `now >= event.nextRetryAt` → 12 へ
12. **MessageEnqueuer** が `MessageEventStore.load(event.messageIdentifier)` で events を取得
13. **MessageEnqueuer** が events を `evolve` で fold し、現在 state を復元
14. **MessageEnqueuer** が `state.status` を判定
    - `RetryScheduled` 以外 → 代替: **重複処理 / 状態不整合**
15. **MessageEnqueuer** が `Message.decide(Enqueue, state)` を呼ぶ
    - 戻り値: `[MessageEnqueued]`
16. **MessageEnqueuer** が `MessageEventStore.appends` で永続化、`EventBus.publishes` で発行 → 後続: send-message UC が起動

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合 (フェーズ 1)

- **発生条件**: ステップ 4 で `state.status` が `TransientlyFailed` 以外
- **動作**: 何もせず ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### 重複処理 / 状態不整合 (フェーズ 2)

- **発生条件**: ステップ 14 で `state.status` が `RetryScheduled` 以外 (例: 並列で `Cancel` コマンドが先に適用された)
- **動作**: 何もせず ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### nextRetryAt 待機中のキャンセル

- **発生条件**: フェーズ 2 の ack 遅延中に `Cancel` コマンドが適用され `state.status = Cancelled` になった場合
- **動作**: ステップ 14 で重複処理判定 → ack して終了
- **結果**:
  - 発行イベント: なし (Cancel 経路で発行済み)
  - 永続化: なし

> 注: ackDeadline 上限超過時は別 ADR で扱う長期予約配信の代替手段に従う (ADR-001 の Open Items 参照)。

## 事後条件 (Postcondition)

### フェーズ 1 完了時

- Message が `RetryScheduled` 状態に遷移し永続化
- `MessageRetryScheduled(nextRetryAt)` event が EventStore に append され EventBus で publish 済み

### フェーズ 2 完了時 (主シナリオ)

- Message が `Queued` 状態に遷移し永続化
- `MessageEnqueued` event が EventStore に append され EventBus で publish 済み
- 後続: チャネル別 dispatcher (send-message UC) が再送試行を実行する

### 代替シナリオ完了時

- システム状態に変化なし (フェーズ 1 / フェーズ 2 のいずれの重複処理時も)

## 出力

なし (内部ユースケース、HTTP 応答なし)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 主集約。`Retry` および `Enqueue` コマンドを発行 | `decide` + `evolve` |
| RetryPolicy | nextRetryAt 算出 (Message 集約内に snapshot として保持) | `state.retryPolicy.nextRetryAt(...)` |

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | events 復元 + Retry / Enqueue event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### フェーズ 1

- `MessageRetryScheduled(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1, nextRetryAt)`

### フェーズ 2

- `MessageEnqueued(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1)`

### 購読する Subscriber

| Subscriber | MessageRetryScheduled | MessageEnqueued | 処理内容 |
| - | - | - | - |
| AuditLogger | ✓ | ✓ | 監査ログ記録 |
| MessageEnqueuer | ✓ | - | フェーズ 2 の Enqueue 発行を担当 |
| DispatchCounterUpdater | - | - | 本イベント未購読 |
| CallerWebhookNotifier | - | - | 本イベント未購読 |
| MessageRetrier | - | - | 本イベント未購読 (自分自身が起こしたイベント) |
| SuppressionListUpdater | - | - | 本イベント未購読 |
| MessageCascadeCanceller | - | - | 本イベント未購読 |

## 関連仕様 (Specification)

`MessageReadyToSendSpec` (message.md 参照) は `RetryScheduled` 状態と `retryPolicy.nextRetryAt(...)` を組み合わせて再送可能性を判定する。本 UC のフェーズ 2 (ack 遅延の解除判定) は本仕様の判定と一致する。

`RetryAllowedSpec` は `state.status = TransientlyFailed` かつ `state.attempts.length < state.retryPolicy.maxAttempts` を判定する。フェーズ 1 の前提条件と一致するため、ステップ 5〜6 の前に `RetryAllowedSpec.isSatisfiedBy(message) = true` を確認する実装としてもよい。
