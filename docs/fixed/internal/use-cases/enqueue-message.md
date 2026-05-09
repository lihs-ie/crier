# メッセージキュー投入ユースケース

## 概要

個別 Message を配送実行キュー (`Queued`) に投入する内部ユースケース。
`MessageInitialized` event を起点に SuppressionList / OptedOut / 予約配信スケジュールを判定し、該当時は `Suppress` / `OptOut` / `Schedule` コマンドへ分岐、いずれにも該当しない通常経路では `Enqueue` コマンドを発行する。

## Bounded Context

Delivery BC (`../bounded-contexts/delivery/`)。message-enqueue-subscriber が実行。

## 主アクター

MessageEnqueuer Subscriber (Cloud Run / Cloud Functions サービス)。
内部 (個別 Message のライフサイクル開始) ユースケース。

## トリガー

Pub/Sub `domain-events` トピックの subscription 受信。
購読対象 event は `MessageInitialized` (本 UC は新規メッセージの初回投入を担当する)。

> 注: 同 Subscriber は `MessageRetryScheduled` も購読し、リトライ経路の再投入を担当する。リトライ経路は retry-message UC で別途記述する。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| event | 初期化イベント | MessageInitialized | 1 | Pub/Sub message のペイロード |

### 入力検証ルール

- `event` は `MessageInitialized` variant であること

## 前提条件 (Precondition)

- 対象 Message が EventStore に存在し、`status = Validated` (MessageInitialized が evolve 済み)

## 主シナリオ (Main Flow)

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as MessageEnqueuer
    participant Suppr as SuppressionListReadRepository
    participant OptOut as OptOutListReadRepository
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    Sub->>Store: load(event.messageIdentifier)
    Store-->>Sub: events[]
    Sub->>Message: evolve(events) → state
    Note over Sub,Message: state.status != Validated → 重複処理 (skip)

    Sub->>Suppr: contains(message.address)
    Suppr-->>Sub: true / false
    alt SuppressionList ヒット
        Sub->>Message: decide(Suppress, state)
        Message-->>Sub: [MessageSuppressed]
        Sub->>Store: appends(...)
        Sub->>Bus: publishes(...)
    else
        Sub->>OptOut: contains(message.address)
        OptOut-->>Sub: true / false
        alt OptOut ヒット
            Sub->>Message: decide(OptOut, state)
            Message-->>Sub: [MessageOptedOut]
            Sub->>Store: appends(...)
            Sub->>Bus: publishes(...)
        else
            alt schedule 指定あり
                Sub->>Message: decide(Schedule, state)
                Message-->>Sub: [MessageScheduled(scheduledAt)]
                Sub->>Store: appends(...)
                Sub->>Bus: publishes(...)
            else
                Sub->>Message: decide(Enqueue, state)
                Message-->>Sub: [MessageEnqueued]
                Sub->>Store: appends(...)
                Sub->>Bus: publishes(...)
            end
        end
    end
```

### 詳細ステップ

1. **MessageEnqueuer** が Pub/Sub message を受信し `event.messageIdentifier` を取得
2. **MessageEnqueuer** が `MessageEventStore.load(event.messageIdentifier)` で events を取得
3. **MessageEnqueuer** が events を `evolve` で fold し、現在 state を復元
4. **MessageEnqueuer** が `state.status` を判定
   - `Validated` 以外 → 代替: **重複処理 / 状態不整合**
5. **MessageEnqueuer** が `SuppressionListReadRepository.contains(message.address)` を実行
   - true → 代替: **SuppressionList ヒット**
6. **MessageEnqueuer** が `OptOutListReadRepository.contains(message.address)` を実行
   - true → 代替: **OptOut ヒット**
7. **MessageEnqueuer** が `state.schedule` を判定
   - 指定あり → 代替: **予約配信**
8. **MessageEnqueuer** が `Message.decide(Enqueue, state)` を呼ぶ
   - 戻り値: `[MessageEnqueued]`
9. **MessageEnqueuer** が `MessageEventStore.appends(messageIdentifier, [MessageEnqueued], expectedVersion=events.length)` で永続化
10. **MessageEnqueuer** が `EventBus.publishes([MessageEnqueued])` で発行

> 注: SuppressionList / OptOutList の集約は本ドキュメント範囲外。MVP ではドメイン層の Repository インターフェース (`SuppressionListReadRepository.contains` / `OptOutListReadRepository.contains`) として参照する。

## 代替シナリオ (Alternative Flow)

### 重複処理 / 状態不整合

- **発生条件**: ステップ 4 で `state.status` が `Validated` 以外
- **動作**: 何もせず ack して終了
- **結果**:
  - 発行イベント: なし
  - 永続化: なし

### SuppressionList ヒット

- **発生条件**: ステップ 5 で `SuppressionListReadRepository.contains(message.address)` が true
- **動作**: `Message.decide(Suppress, state)` を呼び `[MessageSuppressed]` を発行
- **結果**:
  - 発行イベント: `MessageSuppressed`
  - 永続化: あり
  - status: `Suppressed` (終端)

### OptOut ヒット

- **発生条件**: ステップ 6 で `OptOutListReadRepository.contains(message.address)` が true
- **動作**: `Message.decide(OptOut, state)` を呼び `[MessageOptedOut]` を発行
- **結果**:
  - 発行イベント: `MessageOptedOut`
  - 永続化: あり
  - status: `OptedOut` (終端)

### 予約配信

- **発生条件**: ステップ 7 で `state.schedule` が指定あり
- **動作**: `Message.decide(Schedule, state)` を呼び `[MessageScheduled(scheduledAt)]` を発行
- **結果**:
  - 発行イベント: `MessageScheduled(scheduledAt)`
  - 永続化: あり
  - status: `Scheduled` (後続: schedule.scheduledAt まで待ち、別経路で再 Enqueue が起動する想定)

## 事後条件 (Postcondition)

### 主シナリオ完了時

- Message が `Queued` 状態に遷移し永続化
- `MessageEnqueued` event が EventStore に append され EventBus で publish 済み
- 後続: チャネル別 dispatcher (send-message UC) が `channel.{channel}` topic 経由で MessageEnqueued を受信して送信処理を実行する

### 代替シナリオ (SuppressionList / OptOut) 完了時

- Message が `Suppressed` または `OptedOut` 状態 (終端) に遷移し永続化
- `DispatchCounterUpdater` Subscriber が当該 event を受信し、配下 MessageDispatch の counters を `filtered` として更新する

### 代替シナリオ (予約配信) 完了時

- Message が `Scheduled` 状態に遷移し永続化
- 後続: `schedule.scheduledAt` 到達時の再 Enqueue 経路は MVP 範囲外で別 ADR / UC で確定する

### 代替シナリオ (重複処理) 完了時

- システム状態に変化なし

## 出力

なし (内部ユースケース、HTTP 応答なし)。

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| Message | 主集約。`Suppress` / `OptOut` / `Schedule` / `Enqueue` のいずれかを発行 | `decide` + `evolve` |
| SuppressionList | 参照のみ (address ヒット判定) | `SuppressionListReadRepository.contains` |
| OptOutList | 参照のみ (address ヒット判定) | `OptOutListReadRepository.contains` |

> 注: SuppressionList / OptOutList 集約の詳細定義は別ドキュメントで行う。

## 関連 Repository / EventStore

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | events 復元 + 状態遷移 event 永続化 |
| ReadRepository | `SuppressionListReadRepository` | `contains` | address が SuppressionList にヒットするか判定 |
| ReadRepository | `OptOutListReadRepository` | `contains` | address が OptOut しているか判定 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageEnqueued(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1)`

### 代替シナリオ

- SuppressionList ヒット時: `MessageSuppressed(...)`
- OptOut ヒット時: `MessageOptedOut(...)`
- 予約配信時: `MessageScheduled(scheduledAt)`

### 購読する Subscriber

| Subscriber | MessageEnqueued | MessageSuppressed | MessageOptedOut | MessageScheduled | 処理内容 |
| - | - | - | - | - | - |
| AuditLogger | ✓ | ✓ | ✓ | ✓ | 監査ログ記録 |
| DispatchCounterUpdater | - | ✓ | ✓ | ✓ | filtered として counter 更新 |
| CallerWebhookNotifier | - | - | - | - | 本イベント未購読 |
| MessageEnqueuer | - | - | - | - | 自分自身のため受信しない |
| MessageRetrier | - | - | - | - | 本イベント未購読 |
| MessageCascadeCanceller | - | - | - | - | 本イベント未購読 |
| SuppressionListUpdater | - | - | - | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では `SuppressionSpec` / `OptOutSpec` (将来定義予定) を実質的に内包しているが、MVP では `*ReadRepository.contains(address)` で判定し、個別 Specification は使用しない。
