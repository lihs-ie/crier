# オプトアウトリスト (OptOutList)

# コンテキスト

- SuppressionAndOptOut BC が所有する集約の 1 つ
- 特定の Caller × Channel における受信者本人意思での購読停止宛先の集合を保持
- プロバイダ由来の配送不可 (HardBounce / SpamReport) は扱わない (本 BC の `suppression-list.md` の SuppressionList 集約が扱う)
- ライフサイクル: NoList → Active → Archived
- 集約識別子は `(callerIdentifier, channel)` の複合鍵 (ADR-005 §2)

# 集約

## OptOutList

論理モデル (`../../domains/opt-out-list.md` §オプトアウトリスト) と完全一致する。本 BC では論理モデルの仕様をそのまま実装する。

### 共通フィールド (OptOutListFields)

state の各 variant が共通で保持するフィールド。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | OptOutListIdentifier | 1 | (caller, channel) の複合鍵 |
| entries | エントリ | OptOutEntry | 0..N | オプトアウト登録された宛先のリスト |
| timeline | タイムライン | Timeline | 1 | Shared Kernel |

### 状態 (OptOutListState)

OptOutListState はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 受付可 | 備考 |
| - | - | - | - | - |
| NoList | - | - | - | 集約イベント未発生 (`initialState`) |
| Active | fields: OptOutListFields | | ✓ | エントリ追加・参照可能 |
| Archived | fields: OptOutListFields | ✓ | - | アーカイブ済み (Caller アーカイブ連鎖の結果)。エントリ追加不可、参照のみ |

### 不変条件

- `entries` 内に同一 `address` を持つエントリが 2 つ以上存在してはならない (address による一意制約)
- `entries` 内のすべての `OptOutEntry.address` の `channel` は集約識別子の `channel` と一致しなければならない (チャネル整合性)
- `Archived` variant では `entries` の追加・削除は不可 (state 遷移と decide 事前条件で機械的に拒否)
- 集約識別子 `(caller, channel)` は集約生成後に変更不可 (ADR-005 §6)

### Decider

論理モデル (`../../domains/opt-out-list.md` §Decider) を参照する。コマンド・成功時イベント・事前条件違反エラーの対応は論理モデルが一次ソース。

#### コマンド (OptOutListCommand)

| variant | 引数 | 意味 |
| - | - | - |
| AddOptOutEntry | address: Address, source: OptOutSource, occurredAt: Instant | 受信者宛先 1 件をオプトアウトリストに登録 |
| ArchiveList | - | 集約全体をアーカイブ (Caller アーカイブ連鎖) |
| PurgeEntry | address: Address, purgeReason: PurgeReason | 1 件の OptOutEntry を論理削除 (PII 消去、ADR-008)。`evolve` 時に SHA-256 ハッシュ化して `addressDigest` を算出 |

#### Decider テーブル

| コマンド | 事前条件 (state) | 事前条件 (引数) | 成功時イベント | 事前条件違反時 |
| - | - | - | - | - |
| AddOptOutEntry(address, source, occurredAt) | NoList | address.channel が集約識別子の channel と一致 | OptOutListInitialized(caller, channel), OptOutEntryAdded(address, source) | channel 不一致なら ChannelMismatch |
| AddOptOutEntry(address, source, occurredAt) | Active かつ entries に同一 address のエントリが未存在 | address.channel が集約識別子の channel と一致 | OptOutEntryAdded(address, source) | channel 不一致なら ChannelMismatch、address 既存なら no-op (空イベント列) |
| AddOptOutEntry(address, source, occurredAt) | Archived | - | - | InvalidStateForCommand |
| ArchiveList | Active | - | OptOutListArchived | - |
| ArchiveList | NoList または Archived | - | - | InvalidStateForCommand |
| PurgeEntry(address, purgeReason) | Active または Archived かつ entries に同一 address のエントリが存在 | - | OptOutEntryPurged(addressDigest = SHA-256(address.value), purgeReason) | NoList なら InvalidStateForCommand、entries に該当 address なしなら no-op (空イベント列) |

> 補足: `AddOptOutEntry` の重複呼び出し (同一 address) は no-op。Pub/Sub at-least-once 配信に対する重複を集約レベルで吸収する。

#### evolve

| イベント | state 遷移 |
| - | - |
| OptOutListInitialized(caller, channel) | NoList → Active(fields = OptOutListFields { identifier=(caller, channel), entries=[], timeline=Timeline.new(event.occurredAt) }) |
| OptOutEntryAdded(address, source) | Active(f) → Active(f に OptOutEntry { address, source, occurredAt = event.occurredAt } を entries に追加) |
| OptOutListArchived | Active(f) → Archived(f) |
| OptOutEntryPurged(addressDigest, purgeReason) | Active(f) → Active(f.entries から SHA-256(entry.address.value) == addressDigest のエントリを除外) |
| OptOutEntryPurged(addressDigest, purgeReason) | Archived(f) → Archived(f.entries から SHA-256(entry.address.value) == addressDigest のエントリを除外) |

すべての evolve は対象 variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoList`。`OptOutListInitialized` イベントが evolve されるまでこの値。

#### isTerminal

`Archived` variant のとき真。

#### State Query (補助)

`OptOutListState` 上で副作用なしに参照できる query。`NoList` のとき各クエリは未指定扱いの値を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canAcceptEntry | - | 真偽値 | クエリ | エントリ追加が許容されるか (= `Active` variant のみ真) |
| contains | address: Address | 真偽値 | クエリ | 指定 address のエントリが存在するか。`NoList` / `Archived` でも判定可能。channel 不一致時は偽 |
| size | - | 整数 | クエリ | エントリ件数 (0 以上) |
| fields | - | OptOutListFields | 0..1 を返すクエリ | `Active` / `Archived` の共通フィールド。`NoList` のとき未指定 |

# 値オブジェクト

論理モデル (`../../domains/opt-out-list.md` §値オブジェクト) で定義された以下を本 BC で使用する。

| 値オブジェクト | 役割 | 一次ソース |
|---|---|---|
| OptOutListIdentifier | (caller, channel) の複合鍵で識別 (Shared Kernel の Identifier 基底に従う) | `../../domains/opt-out-list.md` §オプトアウトリスト識別子 |
| OptOutEntry | オプトアウト登録された宛先 1 件を表す値オブジェクト | `../../domains/opt-out-list.md` §オプトアウトエントリ |
| OptOutSource | オプトアウト登録の起点 (ProviderWebhook / ReceiverAction / ManualByCaller の variant) | `../../domains/opt-out-list.md` §オプトアウト起点 |
| OptOutListStatePhase | 状態遷移フェーズの軽量列挙 (Active / Archived) | `../../domains/opt-out-list.md` §オプトアウトリスト状態フェーズ |
| Criteria | 検索条件 | `../../domains/opt-out-list.md` §検索条件 |
| OptOutListDecideError | Decider のエラー値 (BC ごと独自定義、Shared Kernel に含めない) | `../../domains/opt-out-list.md` §decide エラー |

## OptOutListIdentifier (再掲)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | 本 BC では `caller-snapshot.md` 経由で参照 |
| channel | チャネル | Channel | 1 | Shared Kernel |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | caller: CallerIdentifier, channel: Channel | OptOutListIdentifier | ファクトリ | - | - | 引数を組み合わせて生成 (失敗しない) |
| equals | other: OptOutListIdentifier | 真偽値 | クエリ | - | - | (caller, channel) の同一性 |

## OptOutSource (再掲)

オプトアウト登録の起点を表す値。受信者本人意思のオプトアウトについて、誰がそれを記録したかを区別する。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| ProviderWebhook | providerEventName: 文字列 | プロバイダの Webhook で受信者の購読停止が通知された (例: SendGrid `unsubscribe`、List-Unsubscribe ヘッダ経由) |
| ReceiverAction | linkToken: 文字列 | crier が発行したオプトアウトリンクを受信者がクリックした (linkToken は使い捨ての一意トークン) |
| ManualByCaller | note: 文字列 | Caller の管理者が受信者からの問い合わせ等を受けて手動でオプトアウト登録 |

### 不変条件

- `ProviderWebhook.providerEventName` は 1 文字以上 200 文字以下
- `ReceiverAction.linkToken` は 1 文字以上 200 文字以下
- `ManualByCaller.note` は 1 文字以上 500 文字以下

## OptOutListDecideError (再掲)

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | command: 文字列, currentState: OptOutListStatePhase または `NoList` | コマンドが現在の state で許容されない |
| ChannelMismatch | expected: Channel, actual: Channel | コマンド引数のチャネルが集約識別子と不一致 |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| OptOutListIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline フィールド | `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| identifier の channel 構成要素 | `Channel` (`../_shared-kernel/channel.md`) |
| occurredAt 引数 | `Instant` (`../_shared-kernel/instant-and-timeline.md`) |
| 入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 関連

- 論理モデル: `../../domains/opt-out-list.md` (一次ソース)
- 対称集約: `suppression-list.md` (本 BC の SuppressionList)
- ADR-005: 集約数 / 識別子 / 永続化方式 / コマンド・イベント名 / PII 保持方針 / Caller アーカイブ連鎖
- ADR-008: PII 消去フロー (PurgeEntry コマンドと Tombstone Event)
- ADR-009 §9-7: 本 BC の 4 サービス構成
- ADR-010 §10-2: BC ごとモデル独立 (本集約は論理モデル一致)
- 内部 ACL: `acl.md` (CallerManagement BC `CallerArchived` の翻訳ルール)
- Repository: `repositories.md` (OptOutListEventStore / OptOutListReadRepository)
- Published Language: `events.md`
