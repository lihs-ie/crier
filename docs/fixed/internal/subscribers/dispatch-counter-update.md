# DispatchCounterUpdater

## 概要

個別 Message の状態変化を購読し、対応する MessageDispatch 集約の `counters` を更新する内部 Subscriber。
counters 更新の結果 `inFlight = 0` に到達した場合は、追加で `MessageDispatchCompleted` event を発行することで MessageDispatch を `Completed` 状態へ遷移させる。
集約間整合性 (Message → MessageDispatch) を eventual consistency で実現する責務を持つ。

## 種別

内部 (集約間整合性)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageRejected | なし | status = Rejected (filtered) |
| MessageSuppressed | なし | status = Suppressed (filtered) |
| MessageOptedOut | なし | status = OptedOut (filtered) |
| MessageScheduled | なし | status = Scheduled (inFlight 内訳変化) |
| MessageDelivered | なし | status = Delivered (succeeded) |
| MessageBounced | なし | status = Bounced (failed) |
| MessageCancelled | なし | status = Cancelled (filtered) |
| MessageAttemptRecorded | `nextStatus IN (Sent, Failed, Exhausted)` | 試行結果から導出される DeliveryStatus 反映 |

## 入力 (Event Payload)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | event.aggregateIdentifier |
| dispatchIdentifier | 送信指示識別子 | MessageDispatchIdentifier | (Message 集約の dispatch field を経由して取得 必要があれば EventStore.load(messageIdentifier)) |
| occurredAt | 発生時刻 | 日時 | |
| (variant 固有 payload) | | | MessageAttemptRecorded の場合は attempt と nextStatus |

## 副作用

- `MessageDispatch` 集約に対して `RecordMessageOutcome(newStatus)` コマンドを発行する。
- `newStatus` は購読イベントの variant から導出する DeliveryStatus:
  - MessageRejected → Rejected
  - MessageSuppressed → Suppressed
  - MessageOptedOut → OptedOut
  - MessageScheduled → Scheduled
  - MessageDelivered → Delivered
  - MessageBounced → Bounced
  - MessageCancelled → Cancelled
  - MessageAttemptRecorded → event.nextStatus (Sent / Failed / Exhausted)

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as DispatchCounterUpdater
    participant MStore as MessageEventStore
    participant DStore as MessageDispatchEventStore
    participant Dispatch as MessageDispatch (Decider)
    participant Bus as EventBus

    Sub->>Sub: handle(event) → newStatus 算出
    Sub->>MStore: load(event.messageIdentifier)
    MStore-->>Sub: events[]
    Sub->>Sub: evolve(events) → state → state.dispatch を取得
    Sub->>DStore: load(state.dispatch)
    DStore-->>Sub: dispatchEvents[]
    Sub->>Dispatch: evolve(dispatchEvents) → dispatchState
    Note over Sub,Dispatch: dispatchState.status が終端 → 重複処理 (skip)

    Sub->>Dispatch: decide(RecordMessageOutcome(newStatus), dispatchState)
    Dispatch-->>Sub: [MessageDispatchCounterUpdated(newCounters)] + (counters.isComplete() なら) [MessageDispatchCompleted]
    Sub->>DStore: appends(dispatchIdentifier, events, expectedVersion)
    Sub->>Bus: publishes(events)
```

### 詳細ステップ

1. Pub/Sub message を受信
2. `handle(event)` で `newStatus` を算出 (event variant から DeliveryStatus を導出、`MessageAttemptRecorded` の場合は payload の `nextStatus` を使用)
3. Message 集約の `dispatch` フィールド取得のため、`MessageEventStore.load(event.messageIdentifier)` で events を取得
4. evolve で Message state を復元、`state.dispatch` (MessageDispatchIdentifier) を取得
5. `MessageDispatchEventStore.load(state.dispatch)` で MessageDispatch の events を取得
6. evolve で MessageDispatch state を復元
7. `dispatchState.status` を判定
   - 終端 (`Rejected` / `Cancelled` / `Completed`) → 代替: **重複処理 / 状態不整合**
8. `MessageDispatch.decide(RecordMessageOutcome(newStatus), dispatchState)` を呼ぶ
   - 戻り値: `[MessageDispatchCounterUpdated(newCounters)]` (常に 1 件)
   - `newCounters.isComplete() = true` の場合は追加で `[MessageDispatchCompleted]` を返す (合計 2 件)
9. `MessageDispatchEventStore.appends(state.dispatch, events, expectedVersion=dispatchEvents.length)` で永続化
10. `EventBus.publishes(events)` で発行

## 代替シナリオ

### 重複処理 / 状態不整合

- **発生条件**: ステップ 7 で `dispatchState.status` が終端 (`Rejected` / `Cancelled` / `Completed`)
- **動作**: 何もせず ack して終了
- **結果**: 発行イベントなし、永続化なし

### expectedVersion 競合

- **発生条件**: ステップ 9 で `appends` が `expectedVersion` mismatch を返した場合 (他の DispatchCounterUpdater インスタンスが先に append した)
- **動作**: 本実行サイクルを中断し ack せず Pub/Sub の retry に委ねる
- **結果**: 再試行時に最新 events を load し直して再評価

## 冪等性

- `eventIdentifier` を冪等性キーとして扱い、同一 event を複数回受信しても counter 更新は 1 回のみ反映される。
- 実装上、MessageDispatch の `counters` は monotonic に進む構造ではないため、`expectedVersion` の楽観的同時実行制御で重複適用を防ぐ。
- 同一 event が異なるインスタンスに重複配送された場合、最初の append が成功し、後続は expectedVersion mismatch で reject される (Pub/Sub retry で再評価)。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| Firestore append エラー (一時的) | Pub/Sub の自動 retry に委ねる (ackDeadline 内に nack) |
| expectedVersion mismatch | nack して retry。最新 events を再 load して再評価 |
| Firestore append エラー (永続的) | 最大試行回数 (subscription 設定) 超過で DLQ へ退避 |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、集約間整合性が破綻するため) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load` | Message state から `dispatch` フィールド取得 |
| EventStore | `MessageDispatchEventStore` | `load`, `appends` | MessageDispatch state 復元 + Counter / Completed event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ (counters.isComplete() = false)

- `MessageDispatchCounterUpdated(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1, newCounters)`

### 主シナリオ (counters.isComplete() = true)

- `MessageDispatchCounterUpdated(...)` + `MessageDispatchCompleted(eventIdentifier, dispatchIdentifier, occurredAt, eventVersion=1)`

## 備考

- `MessageDispatchCompleted` 発行時は `CallerWebhookNotifier` が後続で Caller の Webhook URL に Completed 通知を行う。
- 大量 Dispatch (10k+ Message) の場合、MessageDispatch 集約への並列 append が頻発する可能性があるため、Pub/Sub subscription の concurrency と Firestore のトランザクション競合の発生を監視する。
- 必要に応じて MessageDispatch ごとの ordering key を Pub/Sub に設定し、同一 Dispatch への並列 append を直列化する最適化を検討する。
