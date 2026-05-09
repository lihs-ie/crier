# SuppressionList / OptOutList エントリ消去ユースケース (オペレータ経路)

## 概要

通知基盤の運用者 (operator) が指定した SuppressionList または OptOutList の特定エントリ (Address) を強制消去するユースケース (ADR-008)。`suppression-list.md` および `opt-out-list.md` の Decider に定義された `PurgeEntry(address, purgeReason: PurgeReason)` コマンドを `OperatorOverride(note)` で発行し、`SuppressionEntryPurged` または `OptOutEntryPurged` イベントを記録する。

本 UC は SuppressionList / OptOutList の **個別エントリ** のみを対象とし、Caller の PII 消去は対称な UC `operator-purge-caller-pii.md` で扱う。両者を同時に実行したい場合は両 UC を順次呼び出す。

システム自動経路 (`AutomaticByRetention`、Caller アーカイブ後 36 ヶ月の連鎖消去) は `subscribers/caller-pii-retention-purge.md` で扱う。

## Bounded Context

SuppressionAndOptOut BC (`../bounded-contexts/suppression-and-opt-out/`)

## 主アクター

通知基盤の運用者 (operator)。
operator 専用 IAM role (例: `roles/crier.admin`) を付与された Service Account を経由して呼び出す。

## トリガー

外部 HTTP API 呼び出し (例: `POST /admin/suppression-lists/{callerId}/{channel}/purge-entry` または `POST /admin/opt-out-lists/{callerId}/{channel}/purge-entry`)。
リクエストボディに `address` (消去対象のエントリ宛先) と `note` (消去理由) を含める。

## 入力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| listKind | リスト種別 | 文字列 | 1 | `SuppressionList` または `OptOutList` のいずれか。エンドポイントパスでも識別可能だが入力でも明示 |
| caller | 呼び出し元識別子 | CallerIdentifier | 1 | 集約識別子の構成要素 |
| channel | チャネル | Channel | 1 | 集約識別子の構成要素。Email / SMS / PushFCM / PushAPNs / LINE / Slack |
| address | 消去対象宛先 | Address | 1 | チャネルに対応する Address variant。`address.channel` は `channel` と一致 |
| note | 消去理由 | 文字列 | 1 | 1〜500 文字。後追跡可能性のため必須 |

### 入力検証ルール

- `listKind` は `SuppressionList` または `OptOutList` のいずれか
- `caller` は ULID 形式
- `channel` は許容値のいずれか
- `address.channel` は入力 `channel` と一致 (チャネル整合性)
- `note` は 1 文字以上 500 文字以下

## 前提条件 (Precondition)

- 呼び出し元が operator IAM role (`roles/crier.admin` 等) を保持していること
- 対象 SuppressionList / OptOutList 集約が EventStore に存在し、state が `Active` または `Archived` であること (`NoList` の場合は対象なし)

## 主シナリオ (Main Flow)

```mermaid
sequenceDiagram
    actor Operator
    participant App as Application Service
    participant Store as <List>EventStore
    participant Decider as <List> (Decider)
    participant Bus as EventBus

    Operator->>+App: purgeEntry(listKind, caller, channel, address, note)
    App->>App: operator IAM 検証
    App->>App: 入力検証 (channel 整合性含む)
    App->>App: listIdentifier = (caller, channel)
    App->>Store: load(listIdentifier)
    Store-->>App: events (0..N)
    App->>Decider: evolve(events) → state
    Note over App,Decider: state = NoList → 404
    App->>Decider: decide(PurgeEntry(address, OperatorOverride(note)), state)
    Decider-->>App: [<List>EntryPurged(addressDigest, OperatorOverride(note))] または [] (entry 不在で no-op)
    App->>Store: appends(listIdentifier, [EntryPurged], expectedVersion)
    App->>Bus: publishes([EntryPurged])
    App-->>-Operator: { listIdentifier, addressDigest, purgedAt, purgeReason: OperatorOverride(note) }
```

### 詳細ステップ

1. **Operator** が purge-entry API を呼び出す (`listKind` + `caller` + `channel` + `address` + `note` を指定)
2. **Application Service** が IAM 検証で operator role を確認
   - 失敗 → 代替: **認可失敗 (operator 権限なし)**
3. **Application Service** が入力検証を実行 (channel と address.channel の整合性チェック含む)
   - 失敗 → 代替: **検証失敗**
4. **Application Service** が `listIdentifier = (caller, channel)` を構成
5. **Application Service** が `<List>EventStore.load(listIdentifier)` で events を取得
   - `<List>` は `listKind` に応じて `SuppressionListEventStore` または `OptOutListEventStore`
6. **Application Service** が events を `evolve` で fold し、現在 state を復元
7. **Application Service** が `state` を判定
   - `NoList` → 代替: **未存在**
8. **Application Service** が `<List>.decide(PurgeEntry(address, purgeReason=OperatorOverride(note)), state)` を呼ぶ
9. 戻り値: `[<List>EntryPurged(addressDigest, OperatorOverride(note))]` または entry 不在の場合は `[]` (no-op)
10. 戻り値が空でない場合、`<List>EventStore.appends(listIdentifier, [EntryPurged], expectedVersion=events.length)` で永続化
11. 戻り値が空でない場合、`EventBus.publishes([EntryPurged])` で発行
12. **Application Service** が Operator に `{ listIdentifier, addressDigest, purgedAt, purgeReason: OperatorOverride(note) }` を返却 (entry 不在時も `addressDigest = SHA-256(address.value)` を計算して返却、`purgedAt` は null)

## 代替シナリオ (Alternative Flow)

### 認可失敗 (operator 権限なし)

- **発生条件**: 詳細ステップ 2 で IAM 検証失敗
- **動作**: 認可エラーを返却
- **結果**:
  - HTTP: 401 Unauthorized または 403 Forbidden
  - 発行イベント: なし
  - 永続化: なし

### 検証失敗

- **発生条件**: 詳細ステップ 3 で入力検証ルール違反
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 出力: エラーコード + 違反フィールド一覧 (channel 不一致を含む)
  - 発行イベント: なし
  - 永続化: なし

### 未存在

- **発生条件**: 詳細ステップ 7 で `state = NoList` (該当 (caller, channel) の集約が EventStore に存在しない)
- **動作**: 存在しないものとして応答
- **結果**:
  - HTTP: 404 Not Found
  - 発行イベント: なし
  - 永続化: なし

### entry 不在 (no-op)

- **発生条件**: 詳細ステップ 8 で `<List>.decide` が空イベント列を返却 (entries に同一 address のエントリが存在しない、または既に Purged 済み)
- **動作**: 永続化スキップ + 200 OK 返却 (冪等性)
- **結果**:
  - HTTP: 200 OK
  - 出力: `addressDigest`、`purgedAt = null`、`note` (operator 入力をエコー)
  - 発行イベント: なし
  - 永続化: なし

### state 不整合 (InvalidStateForCommand)

- **発生条件**: 詳細ステップ 8 で `<List>.decide` が `<List>DecideError.InvalidStateForCommand` を返却 (理論上「未存在」で先回り捕捉済みだが防御的に handling)
- **動作**: state 不整合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 発行イベント: なし
  - 永続化: なし

### channel 不一致 (ChannelMismatch)

- **発生条件**: 詳細ステップ 8 で `<List>.decide` が `<List>DecideError.ChannelMismatch` を返却 (入力検証で先回り捕捉済みだが防御的に handling)
- **動作**: 入力エラーを返却
- **結果**:
  - HTTP: 400 Bad Request
  - 発行イベント: なし
  - 永続化: なし

### expectedVersion 競合

- **発生条件**: 詳細ステップ 10 で `<List>EventStore.appends` が `AppendError.ConcurrencyConflict` を返却
- **動作**: 競合エラーを返却
- **結果**:
  - HTTP: 409 Conflict
  - 発行イベント: なし
  - 永続化: なし

## 事後条件 (Postcondition)

### 主シナリオ完了時 (entry 存在時)

- 該当 SuppressionList または OptOutList の `entries` から指定 address のエントリが filter されている (`SuppressionEntryPurged` または `OptOutEntryPurged` イベントが EventStore に append 済み)
- ReadModel `/suppressionLists/{listIdentifier}` または `/optOutLists/{listIdentifier}` の `entries` 配列が反映済み
- `EventBus` 経由でイベントが発行され、`AuditLogger` が監査ログに記録 (`addressDigest` および `note` は平文保持、元 address は記録対象外)

### 主シナリオ完了時 (entry 不在 = no-op)

- システム状態に変化なし
- 永続化・イベント発行なし
- HTTP 200 OK で operator に通知

### 代替シナリオ完了時

- システム状態に変化なし
- 永続化・イベント発行なし

## 出力

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| listIdentifier | リスト識別子 | SuppressionListIdentifier または OptOutListIdentifier | 1 | (caller, channel) の複合鍵 |
| addressDigest | 宛先ハッシュ | 文字列 | 1 | SHA-256 で `address.value` をハッシュ化した値 (元 address は復元不可) |
| purgedAt | 消去時刻 | Instant | 0..1 | 消去成功時のみ存在。entry 不在時は null |
| purgeReason | 消去理由 | PurgeReason | 1 | 常に `OperatorOverride(note)` |

## 関連集約

| 集約 | 役割 | アクセス方法 |
| - | - | - |
| SuppressionList または OptOutList | 主集約。`PurgeEntry(address, OperatorOverride(note))` コマンドを発行 | `decide` + `evolve` |

## 関連 Repository / EventStore / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `SuppressionListEventStore` または `OptOutListEventStore` | `load`, `appends` | events 復元 + Tombstone Event 永続化 |
| EventBus | (port) | `publishes` | ドメインイベント配信 |

## 発行ドメインイベント

| シナリオ | 発行イベント |
| - | - |
| 主シナリオ (SuppressionList) | `SuppressionEntryPurged(eventIdentifier, suppressionListIdentifier, occurredAt, eventVersion=1, addressDigest, purgeReason=OperatorOverride(note))` |
| 主シナリオ (OptOutList) | `OptOutEntryPurged(eventIdentifier, optOutListIdentifier, occurredAt, eventVersion=1, addressDigest, purgeReason=OperatorOverride(note))` |
| entry 不在 (no-op) | なし |

### 購読する Subscriber

| Subscriber | 受信 | 処理内容 |
| - | - | - |
| AuditLogger | ✓ | 監査ログ記録 (`addressDigest` と `note` を保存、元 address は記録しない) |
| (その他) | - | 本イベント未購読 |

## 関連仕様 (Specification)

本ユースケース範囲では Specification は使用しない。

## 備考

- 本 UC は ADR-008 §5.1 の operator 経路のうち、SuppressionList / OptOutList のエントリ消去を扱う。Caller の PII 消去は `operator-purge-caller-pii.md` で扱う。
- `note` は後追跡可能性のため必須。空 / 未指定 / 範囲外はすべて 400 Bad Request。
- entry 不在時は no-op で 200 OK を返す (冪等性)。これにより operator が確認のため再実行しても安全。
- 元 address は EventStore に残存する (`SuppressionEntryAdded` / `OptOutEntryAdded` の payload 経由)。本 UC は「entries 配列からの除外」のみを保証し、EventStore からの完全消去は ADR-008 で対象外と明記。
- 配下リスト全体の一括消去 (Caller アーカイブ連鎖の一部としての全 entry 消去) は本 UC では扱わない。`subscribers/caller-pii-retention-purge.md` の Scheduled Job が当該機能を担う。
- Caller 本人 / 受信者本人による消去経路は本 ADR / UC では扱わない。GDPR 厳密準拠が必要となった段階で別 ADR / UC で追加する。
