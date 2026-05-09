# MessageEnqueuer

## 概要

個別 Message のライフサイクル開始 (新規) およびリトライ経路の再投入を担う内部 Subscriber。
新規メッセージ (`MessageInitialized`) では SuppressionList / OptedOut / 予約配信スケジュールを判定し、`Suppress` / `OptOut` / `Schedule` / `Enqueue` のいずれか 1 つのコマンドを発行する。
リトライメッセージ (`MessageRetryScheduled`) では `nextRetryAt` まで Pub/Sub の ack を遅延し、到達後に `Enqueue` コマンドを発行して `RetryScheduled → Queued` の遷移を起こす。

## 種別

内部 (個別 Message のライフサイクル開始)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageInitialized | なし | 新規メッセージの初回投入 |
| MessageRetryScheduled | なし | リトライ経路の再投入 (nextRetryAt まで ack 遅延) |

## 入力 (Event Payload)

### MessageInitialized

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | event.aggregateIdentifier |
| dispatch | 送信指示識別子 | MessageDispatchIdentifier | 派生元 Dispatch |
| channel | チャネル | Channel | Email / SMS / PushFCM / PushAPNs / LINE / Slack |
| sender | 送り主 | Sender | `channel` に対応する Sender variant |
| address | 宛先 | Address | `channel` に対応する Address variant |
| content | コンテンツ | Content | `channel` に対応する Content variant (レンダリング済み) |
| template | テンプレート識別子 | TemplateIdentifier (0..1) | 任意 |
| schedule | スケジュール | Schedule (0..1) | 予約配信時のみ |
| retryPolicy | リトライポリシー | RetryPolicy | snapshot |
| occurredAt | 発生時刻 | 日時 | |

### MessageRetryScheduled

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | event.aggregateIdentifier |
| nextRetryAt | 次回試行時刻 | 日時 | この時刻まで ack 遅延 |
| occurredAt | 発生時刻 | 日時 | |

## 副作用

### MessageInitialized 受信時

`Message` 集約に対して以下のいずれか 1 つのコマンドを発行する。判定は上から順に評価し、最初に成立した条件のコマンドを採用する。

`SuppressionListReadRepository.contains` および `OptOutListReadRepository.contains` の引数は `(caller, channel, address)` の 3 引数で、`caller` は `MessageDispatchEventStore.load(message.dispatch)` から復元した `dispatch.caller`、`channel` は `message.channel`、`address` は `message.address` を用いる (ADR-005 §2 / §7)。

| 条件 | 発行コマンド | 結果 status |
| - | - | - |
| `SuppressionListReadRepository.contains(dispatch.caller, message.channel, message.address) = true` | `Suppress` | Suppressed (終端) |
| `OptOutListReadRepository.contains(dispatch.caller, message.channel, message.address) = true` | `OptOut` | OptedOut (終端) |
| `state.schedule != null` | `Schedule` | Scheduled |
| 上記いずれにも該当せず | `Enqueue` | Queued |

### MessageRetryScheduled 受信時

`event.nextRetryAt` と現在時刻を比較:

| 条件 | 動作 |
| - | - |
| `now < event.nextRetryAt` | ackDeadline 延長または nack で再配送 (Pub/Sub による再受信を待つ) |
| `now >= event.nextRetryAt` | `Message.decide(Enqueue, state)` を発行 → `MessageEnqueued` event |

## 主シナリオ

### MessageInitialized シーケンス図

```mermaid
sequenceDiagram
    participant Sub as MessageEnqueuer
    participant Suppr as SuppressionListReadRepository
    participant OptOut as OptOutListReadRepository
    participant Store as MessageEventStore
    participant DStore as MessageDispatchEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    Sub->>Store: load(event.messageIdentifier)
    Store-->>Sub: events[]
    Sub->>Message: evolve(events) → state
    Note over Sub,Message: state.status != Validated → 重複処理 (skip)

    Sub->>DStore: load(message.dispatch)
    DStore-->>Sub: dispatchEvents[]
    Sub->>Sub: evolve(dispatchEvents) → dispatch (caller を含む)

    Sub->>Suppr: contains(dispatch.caller, message.channel, message.address)
    Suppr-->>Sub: true / false
    alt SuppressionList ヒット
        Sub->>Message: decide(Suppress, state)
        Message-->>Sub: [MessageSuppressed]
    else
        Sub->>OptOut: contains(dispatch.caller, message.channel, message.address)
        OptOut-->>Sub: true / false
        alt OptOut ヒット
            Sub->>Message: decide(OptOut, state)
            Message-->>Sub: [MessageOptedOut]
        else
            alt schedule 指定あり
                Sub->>Message: decide(Schedule, state)
                Message-->>Sub: [MessageScheduled]
            else
                Sub->>Message: decide(Enqueue, state)
                Message-->>Sub: [MessageEnqueued]
            end
        end
    end
    Sub->>Store: appends(...)
    Sub->>Bus: publishes(...)
```

### MessageRetryScheduled シーケンス図

```mermaid
sequenceDiagram
    participant PubSub as Pub/Sub
    participant Sub as MessageEnqueuer
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    PubSub->>Sub: deliver MessageRetryScheduled
    Sub->>Sub: now < event.nextRetryAt → ackDeadline 延長 / nack
    PubSub->>Sub: redeliver (nextRetryAt 到達後)

    Sub->>Store: load(event.messageIdentifier)
    Store-->>Sub: events[]
    Sub->>Message: evolve(events) → state
    Note over Sub,Message: state.status != RetryScheduled → 重複処理 (skip)

    Sub->>Message: decide(Enqueue, state)
    Message-->>Sub: [MessageEnqueued]
    Sub->>Store: appends(messageIdentifier, events, expectedVersion)
    Sub->>Bus: publishes(events)
```

### 詳細ステップ (MessageInitialized)

1. Pub/Sub message を受信
2. `MessageEventStore.load(event.messageIdentifier)` で events を取得
3. evolve で state 復元
4. `state.status` を判定
   - `Validated` 以外 → 代替: **重複処理 / 状態不整合**
5. `MessageDispatchEventStore.load(message.dispatch)` で MessageDispatch events を取得し evolve で `dispatch.caller` (CallerIdentifier) を復元
6. `SuppressionListReadRepository.contains(dispatch.caller, message.channel, message.address)` を実行
   - true → 代替: **SuppressionList ヒット**
7. `OptOutListReadRepository.contains(dispatch.caller, message.channel, message.address)` を実行
   - true → 代替: **OptOut ヒット**
8. `state.schedule` を判定
   - 指定あり → 代替: **予約配信**
9. `Message.decide(Enqueue, state)` を呼ぶ → `[MessageEnqueued]`
10. `MessageEventStore.appends` で永続化
11. `EventBus.publishes` で発行

### 詳細ステップ (MessageRetryScheduled)

1. Pub/Sub message を受信
2. `event.nextRetryAt` と現在時刻を比較
   - `now < event.nextRetryAt` → ackDeadline 延長または nack で再配送、本サイクル終了
   - `now >= event.nextRetryAt` → 3 へ
3. `MessageEventStore.load(event.messageIdentifier)` で events を取得
4. evolve で state 復元
5. `state.status` を判定
   - `RetryScheduled` 以外 → 代替: **重複処理 / 状態不整合**
6. `Message.decide(Enqueue, state)` を呼ぶ → `[MessageEnqueued]`
7. `MessageEventStore.appends` で永続化
8. `EventBus.publishes` で発行

## 代替シナリオ

### 重複処理 / 状態不整合 (両経路共通)

- **発生条件**: state.status が期待値 (Validated / RetryScheduled) 以外
- **動作**: ack して終了
- **結果**: 副作用なし

### SuppressionList ヒット (MessageInitialized 経路)

- **発生条件**: `SuppressionListReadRepository.contains(dispatch.caller, message.channel, message.address) = true`
- **動作**: `Suppress` コマンド発行 → `MessageSuppressed` event
- **結果**: status = Suppressed (終端)

### OptOut ヒット (MessageInitialized 経路)

- **発生条件**: `OptOutListReadRepository.contains(dispatch.caller, message.channel, message.address) = true`
- **動作**: `OptOut` コマンド発行 → `MessageOptedOut` event
- **結果**: status = OptedOut (終端)

### 予約配信 (MessageInitialized 経路)

- **発生条件**: `state.schedule != null`
- **動作**: `Schedule` コマンド発行 → `MessageScheduled(scheduledAt)` event
- **結果**: status = Scheduled

### nextRetryAt 待機中のキャンセル (MessageRetryScheduled 経路)

- **発生条件**: ack 遅延中に並行で `Cancel` コマンドが適用され `state.status = Cancelled` になった
- **動作**: ステップ 5 で重複処理判定 → ack して終了
- **結果**: 副作用なし

### ackDeadline 上限超過 (MessageRetryScheduled 経路)

- **発生条件**: `event.nextRetryAt` が Pub/Sub の ackDeadline 上限 (10 分)、message retention (デフォルト 7 日) を超える
- **動作**: 別 ADR で扱う長期予約配信の代替手段に従う (ADR-001 Open Items)
- **結果**: MVP 範囲では未対応

## 冪等性

- `eventIdentifier` を冪等性キーとして扱う。
- 状態判定 (status != 期待値で skip) と `MessageEventStore.appends(expectedVersion=...)` の楽観的同時実行制御により、event の重複配送に対しても副作用は 1 回のみ反映される。
- ackDeadline 内に処理を完了できない場合、Pub/Sub が同 event を別インスタンスに配送する可能性があるが、append が先勝ちで他は expectedVersion mismatch で reject される。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| Firestore load / append エラー (一時的) | Pub/Sub の自動 retry |
| expectedVersion mismatch | nack して retry。最新 events を再 load して再評価 |
| SuppressionListReadRepository / OptOutListReadRepository エラー | リトライ。永続失敗で DLQ |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、Message が Validated / RetryScheduled で滞留する) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load`, `appends` | Message events 復元 + 状態遷移 event 永続化 |
| EventStore | `MessageDispatchEventStore` | `load` | message.dispatch から caller (CallerIdentifier) を解決 |
| ReadRepository | `SuppressionListReadRepository` | `contains` | SuppressionList ヒット判定 (引数: caller, channel, address) |
| ReadRepository | `OptOutListReadRepository` | `contains` | OptOut ヒット判定 (引数: caller, channel, address) |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### MessageInitialized 経路

- 主シナリオ: `MessageEnqueued`
- 代替: `MessageSuppressed` / `MessageOptedOut` / `MessageScheduled(scheduledAt)`

### MessageRetryScheduled 経路

- 主シナリオ: `MessageEnqueued`

## 備考

- 本 Subscriber は 2 つの異なる subscription (filter `MessageInitialized`、filter `MessageRetryScheduled`) を保持する。実装上は同一 Cloud Run サービスに 2 ハンドラを配置する想定。
- ackDeadline 延長は Pub/Sub の `modifyAckDeadline` API を利用。長期 (10 分超) の延長は `nack` + 再配送に切り替える運用ルールを徹底する。
- SuppressionList / OptOutList 集約のスコープは ADR-005 で Caller スコープ確定済み。`*ReadRepository.contains` の引数は `(caller, channel, address)` の 3 引数で、Message → Dispatch → Caller の解決チェーンを `MessageDispatchEventStore.load(message.dispatch)` で実施する (CallerWebhookNotifier と同形式)。
- 関連 UC: `enqueue-message.md` (MessageInitialized 経路)、`retry-message.md` (MessageRetryScheduled 経路) を参照。本 Subscriber doc は両 UC の Subscriber 視点の補足設計を記述する。
