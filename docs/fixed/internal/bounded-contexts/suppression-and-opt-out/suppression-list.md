# サプレッションリスト (SuppressionList)

# コンテキスト

- SuppressionAndOptOut BC が所有する集約の 1 つ
- 特定の Caller × Channel における配送不可宛先の集合を保持
- 配送不可の根拠はプロバイダ由来の HardBounce / SpamReport もしくは Caller 管理者の手動操作
- 受信者本人意思のオプトアウトは扱わない (本 BC の `opt-out-list.md` の OptOutList 集約が扱う)
- ライフサイクル: NoList → Active → Archived
- 集約識別子は `(callerIdentifier, channel)` の複合鍵 (ADR-005 §2)

# 集約

## SuppressionList

論理モデル (`../../domains/suppression-list.md` §サプレッションリスト) と完全一致する。本 BC では論理モデルの仕様をそのまま実装する。

### 共通フィールド (SuppressionListFields)

state の各 variant が共通で保持するフィールド。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | SuppressionListIdentifier | 1 | (caller, channel) の複合鍵 |
| entries | エントリ | SuppressionEntry | 0..N | サプレッション登録された宛先のリスト |
| timeline | タイムライン | Timeline | 1 | Shared Kernel |

### 状態 (SuppressionListState)

SuppressionListState はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 受付可 | 備考 |
| - | - | - | - | - |
| NoList | - | - | - | 集約イベント未発生 (`initialState`) |
| Active | fields: SuppressionListFields | | ✓ | エントリ追加・参照可能 |
| Archived | fields: SuppressionListFields | ✓ | - | アーカイブ済み (Caller アーカイブ連鎖の結果)。エントリ追加不可、参照のみ |

### 不変条件

- `entries` 内に同一 `address` を持つエントリが 2 つ以上存在してはならない (address による一意制約)
- `entries` 内のすべての `SuppressionEntry.address` の `channel` は集約識別子の `channel` と一致しなければならない (チャネル整合性)
- `Archived` variant では `entries` の追加・削除は不可 (state 遷移と decide 事前条件で機械的に拒否)
- 集約識別子 `(caller, channel)` は集約生成後に変更不可 (ADR-005 §6)

### Decider

論理モデル (`../../domains/suppression-list.md` §Decider) を参照する。コマンド・成功時イベント・事前条件違反エラーの対応は論理モデルが一次ソース。

#### コマンド (SuppressionListCommand)

| variant | 引数 | 意味 |
| - | - | - |
| AddSuppressionEntry | address: Address, reason: SuppressionReason, source: SuppressionSource, occurredAt: Instant | 受信者宛先 1 件をサプレッションリストに登録 |
| ArchiveList | - | 集約全体をアーカイブ (Caller アーカイブ連鎖) |
| PurgeEntry | address: Address, purgeReason: PurgeReason | 1 件の SuppressionEntry を論理削除 (PII 消去、ADR-008)。`evolve` 時に SHA-256 ハッシュ化して `addressDigest` を算出 |

#### Decider テーブル

| コマンド | 事前条件 (state) | 事前条件 (引数) | 成功時イベント | 事前条件違反時 |
| - | - | - | - | - |
| AddSuppressionEntry(address, reason, source, occurredAt) | NoList | address.channel が集約識別子の channel と一致 | SuppressionListInitialized(caller, channel), SuppressionEntryAdded(address, reason, source) | channel 不一致なら ChannelMismatch |
| AddSuppressionEntry(address, reason, source, occurredAt) | Active かつ entries に同一 address のエントリが未存在 | address.channel が集約識別子の channel と一致 | SuppressionEntryAdded(address, reason, source) | channel 不一致なら ChannelMismatch、address 既存なら no-op (空イベント列) |
| AddSuppressionEntry(address, reason, source, occurredAt) | Archived | - | - | InvalidStateForCommand |
| ArchiveList | Active | - | SuppressionListArchived | - |
| ArchiveList | NoList または Archived | - | - | InvalidStateForCommand |
| PurgeEntry(address, purgeReason) | Active または Archived かつ entries に同一 address のエントリが存在 | - | SuppressionEntryPurged(addressDigest = SHA-256(address.value), purgeReason) | NoList なら InvalidStateForCommand、entries に該当 address なしなら no-op (空イベント列) |

> 補足: `AddSuppressionEntry` の重複呼び出し (同一 address) は no-op。`suppression-list-auto-update-subscriber` の Pub/Sub at-least-once 配信に対する重複を集約レベルで吸収する (`acl.md` の翻訳ルールも本性質に依存)。

#### evolve

| イベント | state 遷移 |
| - | - |
| SuppressionListInitialized(caller, channel) | NoList → Active(fields = SuppressionListFields { identifier=(caller, channel), entries=[], timeline=Timeline.new(event.occurredAt) }) |
| SuppressionEntryAdded(address, reason, source) | Active(f) → Active(f に SuppressionEntry { address, reason, source, occurredAt = event.occurredAt } を entries に追加) |
| SuppressionListArchived | Active(f) → Archived(f) |
| SuppressionEntryPurged(addressDigest, purgeReason) | Active(f) → Active(f.entries から SHA-256(entry.address.value) == addressDigest のエントリを除外) |
| SuppressionEntryPurged(addressDigest, purgeReason) | Archived(f) → Archived(f.entries から SHA-256(entry.address.value) == addressDigest のエントリを除外) |

すべての evolve は対象 variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoList`。`SuppressionListInitialized` イベントが evolve されるまでこの値。

#### isTerminal

`Archived` variant のとき真。

#### State Query (補助)

`SuppressionListState` 上で副作用なしに参照できる query。`NoList` のとき各クエリは未指定扱いの値を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canAcceptEntry | - | 真偽値 | クエリ | エントリ追加が許容されるか (= `Active` variant のみ真) |
| contains | address: Address | 真偽値 | クエリ | 指定 address のエントリが存在するか。`NoList` / `Archived` でも判定可能。channel 不一致時は偽 |
| size | - | 整数 | クエリ | エントリ件数 (0 以上) |
| fields | - | SuppressionListFields | 0..1 を返すクエリ | `Active` / `Archived` の共通フィールド。`NoList` のとき未指定 |

# 値オブジェクト

論理モデル (`../../domains/suppression-list.md` §値オブジェクト) で定義された以下を本 BC で使用する。

| 値オブジェクト | 役割 | 一次ソース |
|---|---|---|
| SuppressionListIdentifier | (caller, channel) の複合鍵で識別 (Shared Kernel の Identifier 基底に従う) | `../../domains/suppression-list.md` §サプレッションリスト識別子 |
| SuppressionEntry | サプレッション登録された宛先 1 件を表す値オブジェクト | `../../domains/suppression-list.md` §サプレッションエントリ |
| SuppressionReason | サプレッション登録の根拠 (HardBounce / SpamReport / ManualSuppression の variant) | `../../domains/suppression-list.md` §サプレッション理由 |
| SuppressionSource | サプレッション登録の起点 (Automatic / Manual の variant) | `../../domains/suppression-list.md` §サプレッション起点 |
| SuppressionListStatePhase | 状態遷移フェーズの軽量列挙 (Active / Archived) | `../../domains/suppression-list.md` §サプレッションリスト状態フェーズ |
| Criteria | 検索条件 | `../../domains/suppression-list.md` §検索条件 |
| SuppressionListDecideError | Decider のエラー値 (BC ごと独自定義、Shared Kernel に含めない) | `../../domains/suppression-list.md` §decide エラー |

## SuppressionListIdentifier (再掲)

本 BC で頻出するため、論理モデルの定義を本ファイルに再掲する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 本 BC では `caller-snapshot.md` 経由で参照 |
| channel | チャネル | Channel | 1 | Shared Kernel |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | caller: CallerIdentifier, channel: Channel | SuppressionListIdentifier | ファクトリ | - | - | 引数を組み合わせて生成 (失敗しない) |
| equals | other: SuppressionListIdentifier | 真偽値 | クエリ | - | - | (caller, channel) の同一性 |

## SuppressionReason (再掲)

| variant | 引数 | 意味 |
| - | - | - |
| HardBounce | providerErrorCode: 文字列 | プロバイダから恒久的な配送失敗が報告された |
| SpamReport | - | 受信者がスパム通報した (プロバイダ Webhook 経由で検出) |
| ManualSuppression | note: 文字列 | Caller の管理者が手動でサプレス登録した |

### 不変条件

- `HardBounce.providerErrorCode` は 1 文字以上 200 文字以下
- `ManualSuppression.note` は 1 文字以上 500 文字以下

## SuppressionSource (再掲)

| 物理名 | 論理名 | 備考 |
| - | - | - |
| Automatic | 自動 | プロバイダ Webhook 経由で機械的に登録 (HardBounce / SpamReport) |
| Manual | 手動 | Caller の管理者が手動操作で登録 |

### SuppressionEntry の不変条件 (Source × Reason)

- `source` が `Automatic` のとき、`reason` は `HardBounce` / `SpamReport` のいずれか
- `source` が `Manual` のとき、`reason` は `ManualSuppression`

## SuppressionListDecideError (再掲)

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | command: 文字列, currentState: SuppressionListStatePhase または `NoList` | コマンドが現在の state で許容されない |
| ChannelMismatch | expected: Channel, actual: Channel | コマンド引数のチャネルが集約識別子と不一致 |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| SuppressionListIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline フィールド | `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| identifier の channel 構成要素 | `Channel` (`../_shared-kernel/channel.md`) |
| occurredAt 引数 | `Instant` (`../_shared-kernel/instant-and-timeline.md`) |
| 入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 関連

- 論理モデル: `../../domains/suppression-list.md` (一次ソース)
- 対称集約: `opt-out-list.md` (本 BC の OptOutList)
- ADR-005: 集約数 / 識別子 / 永続化方式 / コマンド・イベント名 / PII 保持方針 / Caller アーカイブ連鎖
- ADR-008: PII 消去フロー (PurgeEntry コマンドと Tombstone Event)
- ADR-009 §9-7: 本 BC の 4 サービス構成 (operator-suppression-api / suppression-list-auto-update-subscriber / suppression-list-archive-subscriber / opt-out-list-archive-subscriber)
- ADR-010 §10-2: BC ごとモデル独立 (本集約は論理モデル一致)
- 内部 ACL: `acl.md` (Delivery BC `MessageBounced` および CallerManagement BC `CallerArchived` の翻訳ルール)
- Repository: `repositories.md` (SuppressionListEventStore / SuppressionListReadRepository)
- Published Language: `events.md`
