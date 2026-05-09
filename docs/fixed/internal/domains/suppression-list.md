# コンテキスト

- サプレッションリスト

# 集約

## サプレッションリスト (SuppressionList)

特定の Caller × チャネルにおいて、配送不可と判定された宛先 (Address) の集合を保持する集約。配送不可の判定根拠は、プロバイダ由来の HardBounce / SpamReport もしくは Caller の手動操作。受信者本人の購読停止 (オプトアウト) は本集約の対象外で、`opt-out-list.md` の OptOutList 集約が扱う。

集約の状態は `SuppressionListState` という値オブジェクトで、ライフサイクル各段階を variant として表現する。各 variant が固有のフィールド組を保持することで「`Archived` 状態なのにエントリを追加できる」のような illegal state を構造的に排除する。

集約識別子は `(caller, channel)` の複合鍵 (ADR-005 §2)。Caller × Channel ごとに 1 集約として物理的に分散する。

### 共通フィールド (SuppressionListFields)

state の各 variant が共通で保持するフィールド。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | SuppressionListIdentifier | 1 | (caller, channel) の複合鍵 |
| entries | エントリ | SuppressionEntry | 0..N | サプレッション登録された宛先のリスト |
| timeline | タイムライン | Timeline | 1 | |

### 状態 (SuppressionListState)

SuppressionListState はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 受付可 | 備考 |
| - | - | - | - | - |
| NoList | - | - | - | 集約イベント未発生 (`initialState`) |
| Active | fields: SuppressionListFields | | ✓ | エントリ追加・参照可能 |
| Archived | fields: SuppressionListFields | ✓ | - | アーカイブ済み (Caller アーカイブ連鎖の結果)、エントリ追加不可、参照のみ |

### 不変条件

- `entries` 内に同一 `address` を持つエントリが 2 つ以上存在してはならない (address による一意制約)
- `entries` 内のすべての `SuppressionEntry.address` の `channel` は集約識別子の `channel` と一致しなければならない (チャネル整合性)
- `Archived` variant では `entries` の追加・削除は不可 (state 遷移と decide 事前条件で機械的に拒否)

### Decider

SuppressionList 集約は **Decider パターン** で表現される。`decide` (コマンドからイベントを決定) と `evolve` (イベントで状態を更新) の 2 つの純粋関数で構成され、**Pure Event Sourcing** で永続化される。

#### コマンド (SuppressionListCommand)

| variant | 引数 | 意味 |
| - | - | - |
| AddSuppressionEntry | address: Address, reason: SuppressionReason, source: SuppressionSource, occurredAt: Instant | 受信者宛先 1 件をサプレッションリストに登録 |
| ArchiveList | - | 集約全体をアーカイブ (Caller アーカイブ時の連鎖) |
| PurgeEntry | address: Address, purgeReason: PurgeReason | 1 件の SuppressionEntry を論理削除 (PII 消去、ADR-008)。`address` は消去対象を特定する key、`evolve` 時に SHA-256 ハッシュ化して `addressDigest` を算出 |

#### イベント (SuppressionListEvent)

`events.md` の `SuppressionListEvent` を参照。

#### decide

`decide` は受け取った SuppressionListCommand と現在の SuppressionListState から発生すべき SuppressionListEvent のリストを決定する純粋関数。事前条件を満たさないコマンドが渡された場合は `SuppressionListDecideError` を返す。

| コマンド | 事前条件 (state) | 事前条件 (引数) | 成功時イベント | 事前条件違反時 |
| - | - | - | - | - |
| AddSuppressionEntry(address, reason, source, occurredAt) | NoList | address.channel が集約識別子の channel と一致 | SuppressionListInitialized(caller, channel), SuppressionEntryAdded(address, reason, source) | channel 不一致なら ChannelMismatch |
| AddSuppressionEntry(address, reason, source, occurredAt) | Active かつ entries に同一 address のエントリが未存在 | address.channel が集約識別子の channel と一致 | SuppressionEntryAdded(address, reason, source) | channel 不一致なら ChannelMismatch、address 既存なら no-op (空のイベントリストを返す) |
| AddSuppressionEntry(address, reason, source, occurredAt) | Archived | - | - | InvalidStateForCommand |
| ArchiveList | Active | - | SuppressionListArchived | - |
| ArchiveList | NoList または Archived | - | - | InvalidStateForCommand |
| PurgeEntry(address, purgeReason) | Active または Archived かつ entries に同一 address のエントリが存在 | - | SuppressionEntryPurged(addressDigest = SHA-256(address.value), purgeReason) | NoList なら InvalidStateForCommand、entries に該当 address なしなら no-op (空イベント列) |

> 補足: `AddSuppressionEntry` の重複呼び出し (同一 address) は no-op となる。これは subscribers/suppression-list-auto-update.md の冪等性保証 (Pub/Sub at-least-once 配信に対する重複) を集約レベルで吸収するためのもの。

#### evolve

`evolve` は SuppressionListState とイベントから次の SuppressionListState を決定する純粋関数。失敗ケースは持たない。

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

`Archived` variant のとき true。

#### State Query (補助)

`SuppressionListState` 上で副作用なしに参照できる query。`NoList` のとき各クエリは未指定扱いの値を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canAcceptEntry | - | 真偽値 | クエリ | エントリ追加が許容されるか (= `Active` variant のみ true) |
| contains | address: Address | 真偽値 | クエリ | 指定 address のエントリが存在するか。`NoList` / `Archived` でも判定可能 (`Archived` の参照のみは許容)。channel 不一致時は false |
| size | - | 整数 | クエリ | エントリ件数 (0 以上) |
| fields | - | SuppressionListFields | 0..1 を返すクエリ | `Active` / `Archived` の共通フィールド。`NoList` のとき未指定 |

# 値オブジェクト

## サプレッションリスト識別子 (SuppressionListIdentifier)

サプレッションリストを一意に識別する値。Caller × Channel の複合鍵で表現する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | |
| channel | チャネル | Channel | 1 | Email / SMS / PushFCM / PushAPNs / LINE / Slack |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | caller: CallerIdentifier, channel: Channel | SuppressionListIdentifier | ファクトリ | - | - | 引数を組み合わせて生成 (失敗しない) |
| equals | other: SuppressionListIdentifier | 真偽値 | クエリ | - | - | (caller, channel) の同一性 |

## サプレッションエントリ (SuppressionEntry)

サプレッションリストに登録された宛先 1 件を表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| address | 宛先 | Address | 1 | チャネル別の variant (集約識別子の channel と整合) |
| reason | 理由 | SuppressionReason | 1 | サプレッション登録に至った根拠 |
| source | 起点 | SuppressionSource | 1 | 自動 (プロバイダ由来) または手動 (Caller 操作) |
| occurredAt | 発生日時 | Instant | 1 | サプレッションが確定した時刻 |

### 不変条件

- `address.channel` は所属する SuppressionList 集約の channel と一致する (集約レベルでの整合性チェック)
- `source` が `Automatic` のとき、`reason` は `HardBounce` / `SpamReport` のいずれか (手動由来の `ManualByCaller` 等は許容しない)
- `source` が `Manual` のとき、`reason` は `ManualSuppression`

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| matchesAddress | other: Address | 真偽値 | クエリ | - | - | `address` と `other` が一致するか (一意制約判定に使用) |

## サプレッション理由 (SuppressionReason)

サプレッション登録に至った根拠を表す値。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| HardBounce | providerErrorCode: 文字列 | プロバイダから恒久的な配送失敗が報告された (例: SendGrid 5.1.1, Plivo PHONE_NUMBER_INVALID) |
| SpamReport | - | 受信者がスパム通報した (プロバイダ Webhook 経由で検出) |
| ManualSuppression | note: 文字列 | Caller の管理者が手動でサプレス登録した (note は理由の説明) |

### 不変条件

- `HardBounce.providerErrorCode` は 1 文字以上 200 文字以下
- `ManualSuppression.note` は 1 文字以上 500 文字以下

## サプレッション起点 (SuppressionSource)

サプレッション登録の起点を表す値。以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| Automatic | 自動 | プロバイダ Webhook 経由で機械的に登録 (HardBounce / SpamReport) |
| Manual | 手動 | Caller の管理者が手動操作で登録 |

## サプレッションリスト状態フェーズ (SuppressionListStatePhase)

`SuppressionListState` の variant 名を識別する軽量列挙。検索条件・ログ・状態の文字列化など、フィールドを伴わない参照に用いる。

以下のいずれかを取る:

| 物理名 | 論理名 | 終端 | 備考 |
| - | - | - | - |
| Active | 有効 | | エントリ追加・参照可能 |
| Archived | アーカイブ | ✓ | 参照のみ可、追加不可 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canAcceptEntry | - | 真偽値 | クエリ | エントリ追加が許容されるか (= Active のみ true) |

## 検索条件 (Criteria)

ReadRepository の検索引数として用いる値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | サプレッションリストは Caller スコープのため必須 |
| channel | チャネル | Channel | 1 | 集約識別子の構成要素のため必須 |
| address | 宛先 | Address | 0..1 | `contains` 判定用に指定 |
| phase | フェーズ | SuppressionListStatePhase | 0..1 | `Active` 集約のみに絞る等 |

### 不変条件

- `address` を指定する場合、`address.channel` は `channel` と一致しなければならない

## decide エラー (SuppressionListDecideError)

`decide` の事前条件違反を構造化する値。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | command: 文字列, currentState: SuppressionListStatePhase または `NoList` | コマンドが現在の state で許容されない (例: `Archived` への `AddSuppressionEntry`) |
| ChannelMismatch | expected: Channel, actual: Channel | コマンド引数 (例: `AddSuppressionEntry.address`) のチャネルが集約識別子と不一致 |

# 仕様 (Specification)

ADR-005 で確定した Caller スコープ・複合鍵識別子・EventStore + ReadModel 永続化方式に従う。

- 集約識別子: `(caller, channel)` の複合鍵
- スコープ: Caller スコープ (Caller 跨ぎの共有なし)
- 永続化: ADR-001 の Pure Event Sourcing + CQRS パターン (詳細は `infrastructure/suppression-list.md` で確定)
- PII 保持: 無期限保持。GDPR Article 17 に基づく消去請求は Tombstone Event で対応 (Tombstone Event の詳細スキーマは別 ADR で確定)
- Caller アーカイブ連鎖: `CallerArchived` イベント発生時に `ArchiveList` コマンドを発行する Subscriber `SuppressionListArchiver` を配する (CallerArchived イベント自体は別 ADR で定義予定)
