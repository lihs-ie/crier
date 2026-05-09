# SuppressionAndOptOut BC

# コンテキスト

Caller × Channel 単位での「配送不可リスト (SuppressionList)」と「購読停止リスト (OptOutList)」を管理する Bounded Context。両リストは集約として独立し、いずれも `(callerIdentifier, channel)` の複合鍵で識別する (ADR-005 §2)。

両集約の責務は対称的に分離する。

- **SuppressionList**: プロバイダ由来の恒久的配送不可 (HardBounce) / スパム通報 (SpamReport) または Caller 管理者の手動操作で「配送不可」と確定した宛先の集合。受信者本人意思のオプトアウトは扱わない。
- **OptOutList**: 受信者本人意思での購読停止を表す宛先の集合。プロバイダ由来の配送不能・スパム通報は扱わない。

両集約とも Caller アーカイブ連鎖の対象であり、CallerManagement BC の `CallerArchived` イベントを購読する Subscriber 経由で `Archived` 状態へ遷移する (ADR-005 §9)。

本 BC は Caller の権威集約は所有しない。Caller の存在判定および所有者識別は CallerManagement BC からの ACL 経由 snapshot (`caller-snapshot.md`) で表現するが、本 BC で必要な情報は List 所有者の識別子のみ (`CallerIdentifier`) であるため snapshot は最小型となる。

# 含む集約

| 集約 | 責務 | 設計書 |
|---|---|---|
| SuppressionList | (caller, channel) 単位の配送不可宛先集合の管理。Active / Archived ライフサイクル、Decider パターンによる AddSuppressionEntry / ArchiveList / PurgeEntry コマンド | `suppression-list.md` |
| OptOutList | (caller, channel) 単位の受信者購読停止宛先集合の管理。Active / Archived ライフサイクル、Decider パターンによる AddOptOutEntry / ArchiveList / PurgeEntry コマンド | `opt-out-list.md` |

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| operator-purge-suppression-entries | Operator | SuppressionList または OptOutList の特定エントリを論理削除 (Tombstone Event 発行、ADR-008) | `../../use-cases/operator-purge-suppression-entries.md` |

Caller / 受信者本人による直接操作の UC は本 BC では現時点で扱わない (将来 ADR で追加)。SuppressionEntry / OptOutEntry の登録は外部イベントを起点とした Subscriber 経由で行う (`acl.md` 参照)。

# 対応サービス (ADR-013 §13-3、 1 UC / 1 Subscriber = 1 Cloud Run binary)

cabal package `crier-suppression-and-opt-out` の executable stanza として 4 deployable binary を提供する (cabal target: `crier-suppression-and-opt-out:exe:<binary 名>`)。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-suppression-and-opt-out-uc-operator-purge-suppression-entries` | Operator | HTTP (PSC + IAM) | POST /admin/suppression-lists/{callerId}/{channel}/purge-entry および POST /admin/opt-out-lists/{callerId}/{channel}/purge-entry (Operator による特定エントリの論理削除) | UC: `../../use-cases/operator-purge-suppression-entries.md` |
| `crier-suppression-and-opt-out-sub-suppression-list-auto-update` | (内部) | Pub/Sub `domain-events` 購読 | Delivery BC `MessageBounced` (HardBounce 判定) と WebhookIngestion BC `EmailSpamReported` (ADR-011 §11-1 ケース B) を受領し、 SuppressionList に `AddSuppressionEntry` を発行 | Subscriber: `../../subscribers/suppression-list-auto-update.md` |
| `crier-suppression-and-opt-out-sub-suppression-list-archive` | (内部) | Pub/Sub `domain-events` 購読 | CallerManagement BC `CallerRegistered`/`CallerArchived` を受領、 配下 Active SuppressionList を `ArchiveList` へ遷移 | Subscriber: `../../subscribers/suppression-list-archive.md` |
| `crier-suppression-and-opt-out-sub-opt-out-list-archive` | (内部) | Pub/Sub `domain-events` 購読 | CallerManagement BC `CallerArchived` を受領、 配下 Active OptOutList を `ArchiveList` へ遷移 | Subscriber: `../../subscribers/opt-out-list-archive.md` |

> **Note**: 旧 ADR-009 §9-7 の 4 サービス (operator-suppression-api / 3 subscriber、 すべて旧: 独立 cabal package) は ADR-013 §13-3 で同一 `crier-suppression-and-opt-out.cabal` 内 executable stanza として再構成。 deployable Cloud Run binary 数は 4 で変わらず。

# 対応 Subscriber

本 BC は他 BC events を購読する Subscriber を 3 種持つ。すべて受信側 ACL (`acl.md`) で他 BC events を本 BC モデルへ翻訳する。

| Subscriber | 購読対象 BC | 役割 | 一次ソース |
|---|---|---|---|
| `suppression-list-auto-update` | Delivery BC | `MessageBounced` を HardBounce 判定の上 `SuppressionList.AddSuppressionEntry(reason=HardBounce, source=Automatic)` または `AddSuppressionEntry(reason=SpamReport, source=Automatic)` へ翻訳 | `../../subscribers/suppression-list-auto-update.md` |
| `suppression-list-archive` | CallerManagement BC | `CallerArchived` を受領し、当該 Caller 配下の Active な SuppressionList を列挙して各集約に `ArchiveList` を発行 | `../../subscribers/suppression-list-archive.md` |
| `opt-out-list-archive` | CallerManagement BC | `CallerArchived` を受領し、当該 Caller 配下の Active な OptOutList を列挙して各集約に `ArchiveList` を発行 | `../../subscribers/opt-out-list-archive.md` |

本 BC が発行する events は以下の横断 Subscriber が購読する。

- `audit-log-record-subscriber` (横断インフラ層、全 BC events を監査ログに記録)

# Published Language (本 BC が公開する events)

| Event | 集約 | 発生条件 | 主な購読側 |
|---|---|---|---|
| SuppressionListInitialized | SuppressionList | NoList → Active (初回 `AddSuppressionEntry` の連鎖) | audit-log-record-subscriber |
| SuppressionEntryAdded | SuppressionList | Active 状態でのエントリ追加 | audit-log-record-subscriber |
| SuppressionListArchived | SuppressionList | Active → Archived (Caller アーカイブ連鎖) | audit-log-record-subscriber |
| SuppressionEntryPurged | SuppressionList | エントリ論理削除 (Tombstone、ADR-008) | audit-log-record-subscriber |
| OptOutListInitialized | OptOutList | NoList → Active (初回 `AddOptOutEntry` の連鎖) | audit-log-record-subscriber |
| OptOutEntryAdded | OptOutList | Active 状態でのエントリ追加 | audit-log-record-subscriber |
| OptOutListArchived | OptOutList | Active → Archived (Caller アーカイブ連鎖) | audit-log-record-subscriber |
| OptOutEntryPurged | OptOutList | エントリ論理削除 (Tombstone、ADR-008) | audit-log-record-subscriber |

詳細は `events.md` を参照。

# 論理モデルとの関係

本 BC の SuppressionList / OptOutList 集約は論理モデル (`../../domains/suppression-list.md` / `../../domains/opt-out-list.md`) と完全一致する。本 BC は論理モデルをそのまま実装し、独自表現は持たない。論理モデル更新時は本 BC の `suppression-list.md` / `opt-out-list.md` および `events.md` を同 PR で更新する。

CallerIdentifier 等、他 BC の集約に関する型は本 BC では「ACL 経由 snapshot」として最小情報のみを取り扱う。詳細は `caller-snapshot.md` を参照。

# 関連 ADR

- ADR-005 (SuppressionList / OptOutList の集約数 / 識別子 / 永続化方式 / コマンド・イベント名 / PII 保持方針 / Caller アーカイブ連鎖の確定)
- ADR-008 (PII 消去フロー、Operator 経路の `PurgeEntry` コマンドと Tombstone Event の確定)
- ADR-009 §9-7 (BC × 利用者層の両軸乗積、本 BC のサービス棚卸し: 4 サービス構成)
- ADR-010 §10-2 (BC ごとモデル独立、本 BC は論理モデル一致だが独立 cabal package `crier-suppression-and-opt-out-domain` として実装)
- ADR-010 §10-3 (Shared Kernel の範囲)
- ADR-010 §10-4 (Published Language + 受信 BC ACL ルール、本 BC は Delivery BC events と CallerManagement BC events を ACL で翻訳する受信側 BC)
- ADR-010 §10-5 (依存方向ルール: `送信BC.events ← 受信BC.acl ← 受信BC.domain`)

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

| 利用箇所 | Shared Kernel 型 | 一次ソース |
|---|---|---|
| SuppressionListIdentifier / OptOutListIdentifier の基底 | `Identifier` | `../_shared-kernel/identifier.md` |
| timeline / occurredAt フィールド | `Instant` / `Timeline` | `../_shared-kernel/instant-and-timeline.md` |
| 複合鍵 (CallerIdentifier, Channel) の構成要素、Address との整合性検証 | `Channel` | `../_shared-kernel/channel.md` |
| 入力検証エラー (Identifier ファクトリ等) | `ValidationError` | `../_shared-kernel/validation-error.md` |

`I18nMap` / `Language` は本 BC の集約フィールドには登場しないため使用しない。

`PurgeReason` / `RejectionReason` / `CancellationReason` は ADR-010 §10-3 により Shared Kernel に含めず BC ごと独自定義の対象だが、本 BC では `PurgeReason` のみを `PurgeEntry` コマンドの引数として使用する。`PurgeReason` の variant 定義は ADR-008 で CallerManagement BC の PII 消去文脈に固有として定められており、本 BC ではその定義を CallerManagement BC の `PurgeReason` 型として参照する形で利用する (詳細は ADR-010 §10-3 と ADR-008 を参照)。

# 他 BC からの参照モデル (snapshot)

本 BC は以下の他 BC モデルを ACL 経由 snapshot として保持する。snapshot は対応する送信側 BC の events からの射影であり、権威集約は他 BC が所有する。

| snapshot | 元 BC | 用途 | 設計書 |
|---|---|---|---|
| Caller snapshot | CallerManagement BC | List 所有者の識別 (CallerIdentifier のみ) | `caller-snapshot.md` |

本 BC は List 所有者として CallerIdentifier のみを参照すれば十分であり、Caller の Active / Suspended / Archived 状態判定や WebhookSigningSecret ハッシュなどは保持しない (Active 状態判定は SuppressionList / OptOutList 集約への新規エントリ追加ガードとしては運用しない、ADR-006 §8 の SystemAutomatic 経路 Subscriber/Job の責務とする方針)。

# ファイル構成

```
suppression-and-opt-out/
├── README.md             本ファイル
├── suppression-list.md   SuppressionList 集約
├── opt-out-list.md       OptOutList 集約
├── caller-snapshot.md    CallerManagement BC からの ACL 経由参照モデル
├── events.md             Published Language
├── acl.md                Delivery BC events / CallerManagement BC events を本 BC モデルへ翻訳
└── repositories.md       SuppressionListEventStore / SuppressionListReadRepository / OptOutListEventStore / OptOutListReadRepository port
```
