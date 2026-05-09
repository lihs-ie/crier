# MessageRetrier

## 概要

個別 Message が一過性失敗 (`TransientlyFailed`) に到達した際、`RetryPolicy` に基づいて次回試行時刻 (`nextRetryAt`) を算出し、`Retry` コマンドを発行する内部 Subscriber。
発行された `MessageRetryScheduled` event は MessageEnqueuer Subscriber が購読し、ack 遅延後に `Enqueue` コマンドで `Queued` 状態へ戻す (retry-message UC のフェーズ 1 に相当)。

## 種別

内部 (リトライスケジュール)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageAttemptRecorded | `nextStatus = TransientlyFailed` | 一過性失敗のみ。`Sent` / `Failed` / `Exhausted` は対象外 |

## 入力 (Event Payload)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | event.aggregateIdentifier |
| attempt | 配信試行 | DeliveryAttempt | 失敗した試行の詳細 |
| nextStatus | 次状態 | DeliveryStatus | フィルタ済み = `TransientlyFailed` |
| occurredAt | 発生時刻 | 日時 | |

## 副作用

- `Message` 集約に対して `Retry(nextRetryAt)` コマンドを発行する。
- `nextRetryAt` の算出:
  - `Message` 集約を EventStore から復元
  - `state.retryPolicy.nextRetryAt(state.attempts.length, state.attempts.last().attemptedAt)` で純粋関数として計算
  - jitter が有効な場合は `RetryPolicy` 内でランダム揺らぎを加算

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as MessageRetrier
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    Sub->>Sub: handles(event) = true (nextStatus = TransientlyFailed)
    Sub->>Store: load(event.messageIdentifier)
    Store-->>Sub: events[]
    Sub->>Message: evolve(events) → state
    Note over Sub,Message: state.status != TransientlyFailed → 重複処理 (skip)

    Sub->>Sub: lastAttemptAt = state.attempts.last().attemptedAt
    Sub->>Sub: nextRetryAt = state.retryPolicy.nextRetryAt(state.attempts.length, lastAttemptAt)
    Sub->>Message: decide(Retry(nextRetryAt), state)
    Message-->>Sub: [MessageRetryScheduled(nextRetryAt)]
    Sub->>Store: appends(messageIdentifier, events, expectedVersion)
    Sub->>Bus: publishes(events)
```

### 詳細ステップ

1. Pub/Sub message を受信し、`event.nextStatus = TransientlyFailed` を確認
2. `MessageEventStore.load(event.messageIdentifier)` で events を取得
3. evolve で state 復元
4. `state.status` を判定
   - `TransientlyFailed` 以外 → 代替: **重複処理 / 状態不整合**
5. `state.attempts.length < state.retryPolicy.maxAttempts` を確認 (上限未到達)
   - 既に `maxAttempts` に到達している場合 → 代替: **リトライ上限到達 (skip)**
6. `lastAttemptAt = state.attempts.last().attemptedAt` を取得
7. `nextRetryAt = state.retryPolicy.nextRetryAt(state.attempts.length, lastAttemptAt)` を計算
8. `Message.decide(Retry(nextRetryAt), state)` を呼ぶ
   - 戻り値: `[MessageRetryScheduled(nextRetryAt)]`
9. `MessageEventStore.appends(messageIdentifier, events, expectedVersion=events.length)` で永続化
10. `EventBus.publishes(events)` で発行

> 注: ステップ 5 の上限チェックは `RetryAllowedSpec.isSatisfiedBy(message)` (message.md 参照) と等価。Spec を直接利用する実装としてもよい。

## 代替シナリオ

### 重複処理 / 状態不整合

- **発生条件**: ステップ 4 で `state.status` が `TransientlyFailed` 以外
- **動作**: ack して終了
- **結果**: 副作用なし

### リトライ上限到達 (skip)

- **発生条件**: ステップ 5 で `state.attempts.length >= state.retryPolicy.maxAttempts`
- **動作**: ack して終了 (本来 send-message UC で `nextStatus = Exhausted` となる経路を通るため、本 Subscriber がこの経路を担うことは通常ない。防御的に skip)
- **結果**: 副作用なし

### expectedVersion 競合

- **発生条件**: ステップ 9 で `appends` が `expectedVersion` mismatch を返した (例: 並列で `Cancel` コマンドが先に適用された)
- **動作**: nack して Pub/Sub の retry に委ねる
- **結果**: 再試行時に最新 events を load し直し、状態が `Cancelled` 等に変化していれば skip

## 冪等性

- `eventIdentifier` を冪等性キーとして扱う。
- 状態判定 (status != TransientlyFailed で skip) と `expectedVersion` の楽観的同時実行制御により、event の重複配送に対しても `Retry` コマンドは 1 回のみ発行される。
- 同一 message に対する `Retry` コマンドの再発行は、status 判定 (TransientlyFailed → RetryScheduled に遷移済み) で防がれる。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| Firestore load / append エラー (一時的) | Pub/Sub の自動 retry |
| expectedVersion mismatch | nack して retry。最新 events を再 load して再評価 |
| RetryPolicy.nextRetryAt 算出エラー (不正な retryPolicy) | DLQ + オペレータ通知 (重要度: 中、retryPolicy が破損しているため再送が止まる) |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、Message が TransientlyFailed で滞留する) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | Message events 復元 + Retry event 永続化 |
| ValueObject | `RetryPolicy` | `nextRetryAt` | nextRetryAt 算出 (Message 集約内に snapshot) |
| ValueObject | `RetryAllowedSpec` | `isSatisfiedBy` | リトライ可能判定 (オプション) |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- `MessageRetryScheduled(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1, nextRetryAt)`

### 代替シナリオ

- なし

## 備考

- 本 Subscriber と MessageEnqueuer は別の Cloud Run サービスとして実装するか、同一サービス内の別ハンドラとするかは ADR-001 の「サービス分割」決定に従う (現状は独立 Subscriber として位置づけ)。
- `RetryPolicy.jitter` が有効な場合、各 attempt の `nextRetryAt` がランダムに分散するため、同時に多数の Message が TransientlyFailed になっても再送タイミングが集中せず、外部プロバイダへの瞬間的な負荷を回避できる。
- 関連 UC: `retry-message.md` のフェーズ 1 を参照。本 Subscriber doc は同 UC の Subscriber 視点の補足設計を記述する。
