# MessageCascadeCanceller

## 概要

MessageDispatch が全体キャンセルされた際、配下の非終端 Message を連動キャンセルする内部 Subscriber。
`MessageDispatchCancelled` event を購読し、`MessageReadRepository.search(Criteria)` で対象 Dispatch の非終端 Message を列挙、各 Message に `Cancel` コマンドを発行する。
集約間整合性 (MessageDispatch → 配下 Message 群) を eventual consistency で実現する責務を持つ。

## 種別

内部 (集約間整合性)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageDispatchCancelled | なし | Dispatch 全体キャンセルの起点 |

## 入力 (Event Payload)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| dispatchIdentifier | 送信指示識別子 | MessageDispatchIdentifier | event.aggregateIdentifier |
| reason | キャンセル理由 | 文字列? | 任意 |
| occurredAt | 発生時刻 | 日時 | |

## 副作用

- `MessageReadRepository.search(Criteria)` で当該 Dispatch 配下の非終端 Message を列挙する。
- 各 Message に `Cancel` コマンドを発行する (Decider の事前条件「非終端状態」を満たすもののみ)。
- 大量 Message に対しては chunked batch で発行する (実装詳細)。

### 検索条件

```
Criteria {
    dispatch: <event.dispatchIdentifier>,
    status: [Validated, Throttled, Scheduled, RetryScheduled, Queued, Dispatching, TransientlyFailed, Sent, Delivered, Read],
    limit: <chunk size>,
    offset: <pagination>
}
```

> 注: 終端状態 (`Rejected` / `Suppressed` / `OptedOut` / `Cancelled` / `Clicked` / `Bounced` / `Failed` / `Exhausted`) は対象外。Cancel の事前条件「非終端状態」と一致。

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as MessageCascadeCanceller
    participant MRepo as MessageReadRepository
    participant Store as MessageEventStore
    participant Message as Message (Decider)
    participant Bus as EventBus

    Sub->>Sub: handles(event) = true (MessageDispatchCancelled)
    loop chunked batch
        Sub->>MRepo: search(Criteria { dispatch, status: 非終端, limit, offset })
        MRepo-->>Sub: messages[]
        loop 各 message
            Sub->>Store: load(message.identifier)
            Store-->>Sub: events[]
            Sub->>Message: evolve(events) → state
            Note over Sub,Message: state.status が終端 → skip
            Sub->>Message: decide(Cancel, state)
            Message-->>Sub: [MessageCancelled]
            Sub->>Store: appends(message.identifier, events, expectedVersion)
            Sub->>Bus: publishes(events)
        end
        Note over Sub,MRepo: messages.length = limit ならページング継続
    end
```

### 詳細ステップ

1. Pub/Sub message を受信
2. `chunkSize` を決定 (例: 1000) し、`offset = 0` で開始
3. `MessageReadRepository.search(Criteria { dispatch=event.dispatchIdentifier, status=[非終端], limit=chunkSize, offset })` を実行
4. 取得した `messages` の各々について以下を繰り返す:
   1. `MessageEventStore.load(message.identifier)` で events を取得
   2. evolve で state 復元
   3. `state.status` を判定
      - 終端状態 → skip (search 結果と eventual consistency のずれを吸収)
   4. `Message.decide(Cancel, state)` を呼ぶ → `[MessageCancelled]`
   5. `MessageEventStore.appends(message.identifier, events, expectedVersion=events.length)` で永続化
   6. `EventBus.publishes(events)` で発行
5. `messages.length == chunkSize` の場合、`offset += chunkSize` でステップ 3 に戻る (ページング継続)
6. すべての非終端 Message を処理し終えたら ack

## 代替シナリオ

### 既終端の Message (skip)

- **発生条件**: ステップ 4-3 で個別 Message の `state.status` が終端 (Read Model の eventual consistency により、search 結果には含まれていたが個別 Message は既に終端遷移済み)
- **動作**: skip して次の message へ
- **結果**: 副作用なし

### expectedVersion 競合

- **発生条件**: ステップ 4-5 で `appends` が `expectedVersion` mismatch を返した (並列で他の Subscriber や UC が同 message を更新した)
- **動作**: 当該 message のみ最新 events を再 load → state 判定 → 終端なら skip、非終端なら再度 Cancel コマンド発行
- **結果**: 楽観的同時実行制御で正しく解決

### Read Model の遅延

- **発生条件**: search 結果に新しく作成された Message が含まれていない (expand-dispatch で生成されたが Read Model のプロジェクションが追いついていない)
- **動作**: 当該 Message は別経路でカバーする必要がある (例: MessageInitialized 時に MessageEnqueuer が `state.dispatch` の status を確認し、Cancelled なら `Cancel` コマンドへ分岐するガード処理)
- **結果**: MVP では Read Model の遅延が許容範囲内であることを前提とする。長期的にはガード処理を MessageEnqueuer に追加する設計を検討 (Open Items)

### 大規模 Dispatch (10k+ Message)

- **発生条件**: 配下 Message 数が大量で、1 回の Pub/Sub message ハンドリングで全件処理できない
- **動作**: chunked batch で進捗管理する。Pub/Sub の ackDeadline 超過前に modifyAckDeadline で延長、または進捗を Firestore に保存して再起動可能にする
- **結果**: 全件処理完了まで継続実行

## 冪等性

- `eventIdentifier` を冪等性キーとして扱う (MessageDispatchCancelled の重複配送に対応)。
- 各 Message レベルでは、状態判定 (終端なら skip) と `expectedVersion` の楽観的同時実行制御により、Cancel コマンドの重複発行を防ぐ。
- `Cancel` コマンドが既に適用済み (`status = Cancelled`) の Message は、Decider の事前条件「非終端状態」で reject されるため、event は発行されない。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| MessageReadRepository.search エラー (一時的) | Pub/Sub の自動 retry |
| Firestore load / append エラー (一時的) | nack して retry |
| expectedVersion mismatch | 当該 message を再 load して再評価 |
| 部分的失敗 (10k 件中 9k 成功 + 1k 失敗) | nack して全体 retry。冪等性により再実行で正しく完了する |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、Dispatch がキャンセルされたが配下 Message が一部送信される可能性) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `MessageReadRepository` | `search` | 非終端 Message の列挙 |
| EventStore | `MessageEventStore` | `load`, `appends` | 個別 Message の events 復元 + Cancel event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- 各 Message について `MessageCancelled(eventIdentifier, messageIdentifier, occurredAt, eventVersion=1)` (件数は配下の非終端 Message 数に応じて 0..N)

### 代替シナリオ (既終端 Message)

- なし

## 備考

- 本 Subscriber は MessageDispatch から配下 Message への eventual consistency を担う中核コンポーネント。Read Model の鮮度と search のページング戦略がスケーラビリティの鍵となる。
- 大規模 Dispatch (10k+ Message) のハンドリングは Cloud Run の単一インスタンスで完結させると ackDeadline (最大 10 分) を超えるリスクがある。chunk size と並列実行 (Pub/Sub の concurrency 設定) で吐き出し速度を調整する。
- 進捗の永続化 (Firestore に offset を保存) を実装するか、Pub/Sub message を chunk ごとに分割発行 (cascade cancel orchestrator の導入) するかは別 ADR で確定する。
- Read Model の遅延に起因する取りこぼし対策として、MessageInitialized 受信時の MessageEnqueuer 側で `state.dispatch` の status をガードする実装を検討する (Open Items)。
- `Cancel` コマンドの結果として発行される `MessageCancelled` event は `DispatchCounterUpdater` Subscriber が購読し、`filtered` カウンターを更新する。これにより MessageDispatch の `counters` も Cancelled 反映後に正しい状態へ収束する。
