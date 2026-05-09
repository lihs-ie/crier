# SuppressionListArchiver

## 概要

Caller がアーカイブされた際、当該 Caller 配下の全 SuppressionList 集約 (Caller × Channel ごとに最大 6 集約) に対して `ArchiveList` コマンドを発行する内部 Subscriber。
`CallerArchived` event を購読し、`SuppressionListReadRepository.search(Criteria)` で当該 Caller の Active な SuppressionList を列挙、各集約に `ArchiveList` を適用して `SuppressionListArchived` event を発行する。
Caller アーカイブと配下 SuppressionList の eventual consistency を担う。

## 種別

内部 (集約間整合性)

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| CallerArchived | なし | Caller のアーカイブ起点 (ADR-006 で確定) |

## 入力 (Event Payload)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー |
| callerIdentifier | 呼び出し元識別子 | CallerIdentifier | event.aggregateIdentifier |
| occurredAt | 発生時刻 | 日時 | |

> 注: `CallerArchived` の追加 payload は ADR-006 で `source: ArchiveSource` (RequestedByCaller / OperatorOverride / SystemAutomatic) を保持する設計が確定している。本 Subscriber は `callerIdentifier` のみを参照し、`source` には依存しない (3 経路すべてに対して同一の連鎖を実行)。

## 副作用

- `SuppressionListReadRepository.search(Criteria { caller=event.callerIdentifier, phase=Active })` で当該 Caller の Active な SuppressionList を列挙する。
- 各 SuppressionList に `ArchiveList` コマンドを発行する。
- 1 Caller あたりの SuppressionList は最大でも Channel 数分 (Email / SMS / PushFCM / PushAPNs / LINE / Slack の 6 個) となるため、chunked batch やページングは不要。

### 検索条件

```
Criteria {
    caller: <event.callerIdentifier>,
    phase: Active
}
```

> 注: `Archived` 状態の SuppressionList は対象外 (再アーカイブは no-op だが事前条件で reject される)。

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as SuppressionListArchiver
    participant SRepo as SuppressionListReadRepository
    participant SStore as SuppressionListEventStore
    participant SList as SuppressionList (Decider)
    participant Bus as EventBus

    Sub->>Sub: handles(event) = true (CallerArchived)
    Sub->>SRepo: search(Criteria { caller, phase=Active })
    SRepo-->>Sub: lists[]  (最大 6 件)
    loop 各 list
        Sub->>SStore: load(list.identifier)
        SStore-->>Sub: events[]
        Sub->>SList: evolve(events) → state
        Note over Sub,SList: state が Active 以外 → skip
        Sub->>SList: decide(ArchiveList, state)
        SList-->>Sub: [SuppressionListArchived]
        Sub->>SStore: appends(list.identifier, events, expectedVersion)
        Sub->>Bus: publishes(events)
    end
```

### 詳細ステップ

1. Pub/Sub message を受信
2. `SuppressionListReadRepository.search(Criteria { caller=event.callerIdentifier, phase=Active })` を実行
3. 取得した `lists` の各々について以下を繰り返す:
   1. `SuppressionListEventStore.load(list.identifier)` で events を取得
   2. evolve で state 復元
   3. `state` を判定
      - `Active` 以外 → skip (Read Model と EventStore の eventual consistency のずれを吸収)
   4. `SuppressionList.decide(ArchiveList, state)` を呼ぶ → `[SuppressionListArchived]`
   5. `SuppressionListEventStore.appends(list.identifier, events, expectedVersion=events.length)` で永続化
   6. `EventBus.publishes(events)` で発行
4. すべての SuppressionList を処理し終えたら ack

## 代替シナリオ

### 既 Archived の SuppressionList (skip)

- **発生条件**: ステップ 3-3 で個別 SuppressionList の state が `Archived` (Read Model の eventual consistency により、search 結果には含まれていたが個別集約は既に Archived 遷移済み)
- **動作**: skip して次の list へ
- **結果**: 副作用なし

### expectedVersion 競合

- **発生条件**: ステップ 3-5 で `appends` が `expectedVersion` mismatch を返した (並列で他の Subscriber や UC が同 SuppressionList を更新した)
- **動作**: 当該 list のみ最新 events を再 load → state 判定 → `Archived` なら skip、`Active` なら再度 ArchiveList コマンド発行
- **結果**: 楽観的同時実行制御で正しく解決

### Read Model の遅延 (新規 SuppressionList の取りこぼし)

- **発生条件**: `CallerArchived` 受信時点で、ある (caller, channel) の SuppressionList が EventStore には作成済みだが Read Model のプロジェクションが追いついておらず search 結果に含まれない
- **動作**: 当該 SuppressionList は本 Subscriber の処理対象から漏れる。Caller アーカイブ後に新規エントリ追加が来た場合のガード (`AddSuppressionEntry` を `CallerArchived` 後に拒否する等) は ADR-006 §8 で SystemAutomatic 経路の Subscriber/Job 仕様の一部として確定する
- **結果**: MVP では取りこぼしを許容する想定。詳細はガード仕様の確定後に再評価

## 冪等性

- `eventIdentifier` を冪等性キーとして扱う (CallerArchived の重複配送に対応)。
- 各 SuppressionList レベルでは、状態判定 (`Archived` なら skip) と `expectedVersion` の楽観的同時実行制御により、`ArchiveList` コマンドの重複発行を防ぐ。
- `ArchiveList` コマンドが既に適用済み (`state = Archived`) の SuppressionList は、Decider の事前条件で `InvalidStateForCommand` エラーを返すため、event は発行されない。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| SuppressionListReadRepository.search エラー (一時的) | Pub/Sub の自動 retry |
| Firestore load / append エラー (一時的) | nack して retry |
| expectedVersion mismatch | 当該 list を再 load して再評価 |
| 部分的失敗 (6 件中 4 件成功 + 2 件失敗) | nack して全体 retry。冪等性により再実行で正しく完了する |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 低、Caller がアーカイブされたが配下 SuppressionList が Active のまま残るため、当該 Caller での新規送信は Caller アーカイブにより別経路で抑止される想定) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `SuppressionListReadRepository` | `search` | 当該 Caller の Active な SuppressionList の列挙 |
| EventStore | `SuppressionListEventStore` | `load`, `appends` | 個別 SuppressionList の events 復元 + Archive event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

### 主シナリオ

- 各 SuppressionList について `SuppressionListArchived(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1)` (件数は当該 Caller の Active な SuppressionList 数に応じて 0..6)

### 代替シナリオ (既 Archived の SuppressionList)

- なし

## 備考

- 本 Subscriber は ADR-005 §9 で確定した「Caller アーカイブ時の連鎖」を実装する。前提となる `CallerArchived` event は ADR-006 で確定済み。
- 1 Caller あたりの SuppressionList は最大 6 集約 (Channel 種類数) のため、chunked batch やページングは不要。Cloud Run の単一インスタンスで完結する想定。
- OptOutList 集約の連鎖アーカイブは対称な Subscriber `OptOutListArchiver` が担う (`opt-out-list-archive.md` 参照)。
- Caller アーカイブ後に新規 `AddSuppressionEntry` コマンドが到達した場合のガード (Caller アーカイブ済みの集約への新規エントリを拒否する仕組み) は本 Subscriber の責務外。送信フロー全体のガードは ADR-006 §8 の SystemAutomatic 経路 Subscriber/Job の仕様確定とともに別途定める。
