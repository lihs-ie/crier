# サプレッションリスト

# 対応集約

- サプレッションリスト (SuppressionList)

# 利用する永続化ストアプラットフォーム

Firestore (Native mode)

Pure Event Sourcing + CQRS を採用するため、本集約は **EventStore (Write 側)** と **Read Model / projection (Read 側)** の 2 系統を Firestore 上に並置する (ADR-001 / ADR-005)。両者で同じ document を共有しない。

# キー設計（キー設計が必要なプラットフォームの場合にのみ記載する）

ADR-001「通知基盤 crier のベースアーキテクチャ」で確定したコレクションパス設計に従う。集約識別子 `SuppressionListIdentifier` は `(caller: CallerIdentifier, channel: Channel)` の複合鍵 (ADR-005 §2) のため、Firestore document ID は両者を直列化して保存する。

## EventStore (Write 側)

```
/aggregates/SuppressionList/{suppressionListIdentifier}/events/{seq}
```

- `aggregateType` セグメント: 集約名 `SuppressionList` を固定値で使用
- `aggregateId` セグメント: `{caller.value}_{channel}` 形式 (例: `01HXYZABCDEFGHJKMNPQRSTUVW_Email`)
  - `caller.value`: ULID 26 文字
  - `channel`: 物理名 (`Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack`)
  - 区切り文字は `_` (Channel 物理名にハイフン・アンダースコアが含まれないため衝突なし)
- `seq` セグメント: 0 始まりの append 順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (時系列順のクエリで自然順序ソートが可能)
- 楽観的並行制御: `expectedVersion` を events サブコレクションの現在の document 件数と Firestore トランザクション内で照合

## Read Model (Read 側)

```
/suppressionLists/{suppressionListIdentifier}
```

- document ID: `{caller.value}_{channel}` (EventStore と同形式)
- `state.phase` フィールドで variant を識別する (`Active` / `Archived`)。`NoList` は projection が存在しないため Read Model に到達しない (`SuppressionListInitialized` イベントを起点に projection 開始)
- `entries` 配列を document 直下に保持。配列要素のサイズは Firestore document 1MB 上限 (ADR-005 negative impact 1) の制約を受けるため、ADR-005 §再評価のトリガにより 800KB 超過時は集約識別子設計を再評価する

# 制約

- **ユニーク**: `suppressionListIdentifier` (= `(caller, channel)` 複合鍵) を一意とする。Firestore document ID の自然な一意性で保証される
- **チャネル整合性**: `entries` 内のすべての `SuppressionEntry.address` の `channel` は集約識別子の `channel` と一致する (ドメイン側の不変条件で担保、Firestore 側で重ねて検証はしない)
- **エントリ一意性**: `entries` 内に同一 `address` を持つエントリが 2 つ以上存在しない (Decider の事前条件で担保)
- **不変フィールド**: `identifier` は `SuppressionListInitialized` イベント以降変更されない
- **読み取り専用フィールドの伝播**: `timeline.createdAt` は `SuppressionListInitialized` 時点の値を維持し、それ以降のイベントでは `timeline.updatedAt` のみが更新される
- **Tombstone**: `SuppressionEntryPurged` (ADR-008) は entries から該当 entry を filter する論理削除。元 `SuppressionEntryAdded` の payload は EventStore に保持される

# マッピング

集約のドメインモデル表現と永続化ストア上の値のマッピング表を記載する。

EventStore 側はイベント列のマッピング、Read Model 側は集約スナップショットのマッピングを並置する。SuppressionListFields (identifier / entries / timeline) は SuppressionListState の `Active` / `Archived` の 2 variant 共通フィールドのため、Read Model document のトップレベルに展開し、variant 識別子のみ `state.phase` に格納する。共通部品 (`state.phase` / `SuppressionEntry` / `Address` / `PurgeReason` / `Timeline`) は末尾の「共通サブマッピング」節で 1 度だけ定義し、本表からそこを参照する。

## EventStore マッピング

events サブコレクション配下の 1 document = 1 SuppressionListEvent。集約のスナップショット保存は行わず、`load` 時に全 events を `evolve` で復元する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (シーケンス番号) | seq | 整数 | document ID。0 始まりの append 順序 |
| (集約バージョン) | version | 整数 | append 完了後の集約バージョン (= seq + 1)。`expectedVersion` 検証は events サブコレクションの document 件数を用いる |
| SuppressionListEvent variant 名 | type | 文字列 | `SuppressionListInitialized` / `SuppressionEntryAdded` / `SuppressionListArchived` / `SuppressionEntryPurged` |
| イベント発生時刻 | occurredAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| イベント本体 | payload | マップ | variant ごとに保持フィールドが異なる。`SuppressionListInitialized` は caller (文字列) と channel (文字列)、`SuppressionEntryAdded` は address (共通サブマッピング §Address) と reason (共通サブマッピング §SuppressionReason) と source (文字列)、`SuppressionEntryPurged` は addressDigest (文字列) と purgeReason (共通サブマッピング §PurgeReason)、`SuppressionListArchived` は空 |

> 注: `SuppressionEntryAdded` の payload に `occurredAt` は持たせず `DomainEvent.occurredAt` を流用する (events.md 参照)。`SuppressionEntry.occurredAt` は evolve 時に event.occurredAt から復元する。

## Read Model マッピング

`/suppressionLists/{suppressionListIdentifier}` 配下に集約スナップショットを保存する。`state.phase` で variant を識別する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| identifier (= caller + channel) | (document ID) | 文字列 | `{caller.value}_{channel}`。document ID として直接使用 |
| identifier.caller.value | caller | 文字列 | クエリ容易性のためトップレベルにも保存 (ULID) |
| identifier.channel | channel | 文字列 | クエリ容易性のためトップレベルにも保存 (Channel 物理名) |
| entries | entries | 配列 | 各要素は共通サブマッピング §SuppressionEntry を参照 |
| state | state | マップ | 共通サブマッピング §state.phase を参照 (Active / Archived のみ) |
| timeline | timeline | マップ | 共通サブマッピング §Timeline を参照 |

> 注: `SuppressionEntryPurged` event 適用後、`entries` 配列から該当 entry を filter で除外する。物理削除ではなく projection レベルでの除外で、EventStore の event 自体は保持される。

## 共通サブマッピング

variant 横断で共通に使用する部品を以下に定義する。EventStore 側 payload と Read Model 側の双方から参照する。

### state (`state.phase`)

SuppressionListState を `state.phase` フィールドで識別する。`NoList` は Read Model に到達しないため保存対象外。`Active` / `Archived` のいずれにも variant 固有フィールドは存在しない (SuppressionListFields がトップレベル展開のため、variant 個別の payload は不要)。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| state (variant 識別子) | state.phase | 文字列 | `Active` または `Archived`。`NoList` は Read Model に到達しない |

### SuppressionEntry

`entries` 配列の 1 要素として保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| address | address | マップ | 共通サブマッピング §Address を参照 |
| reason | reason | マップ | 共通サブマッピング §SuppressionReason を参照 |
| source | source | 文字列 | `Automatic` または `Manual` |
| occurredAt | occurredAt | タイムスタンプ | `SuppressionEntryAdded` event の occurredAt |

### Address

Address は variant 型値オブジェクト (`message.md` のチャネル別 Address variant に対応)。tagged document 形式で保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| Address (variant 識別子) | address.kind | 文字列 | `EmailAddressVariant` / `SMSPhoneNumberVariant` / `FCMRegistrationTokenVariant` / `APNsDeviceTokenVariant` / `LineRecipientVariant` / `SlackRecipientVariant` 等 |
| Address.value | address.value | 文字列 | variant に対応する文字列値 (Email アドレス / E.164 電話番号 / FCM トークン 等)。詳細は `message.md` の Address variant 定義を参照 |

> 注: チャネル別 variant のフィールド名と保存形式の詳細は `infrastructure/message.md` の Address マッピングと統一する。本ドキュメントでは tagged document の論理形のみを記述する。

### SuppressionReason

`SuppressionReason` を tagged document 形式で保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| SuppressionReason (variant 識別子) | reason.kind | 文字列 | `HardBounce` / `SpamReport` / `ManualSuppression` のいずれか |
| HardBounce.providerErrorCode | reason.providerErrorCode | 文字列 | `kind = HardBounce` のときのみ存在。1〜200 文字 |
| ManualSuppression.note | reason.note | 文字列 | `kind = ManualSuppression` のときのみ存在。1〜500 文字 |

> 注: `kind = SpamReport` のときは `reason` マップに `kind` フィールドのみが存在する。

### PurgeReason

`PurgeReason` を tagged document 形式で保存する (ADR-008)。infrastructure/caller.md の §PurgeReason と同形式 (3 集約共通の値オブジェクト)。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| PurgeReason (variant 識別子) | purgeReason.kind | 文字列 | `OperatorOverride` または `AutomaticByRetention` |
| OperatorOverride.note | purgeReason.note | 文字列 | `kind = OperatorOverride` のときのみ存在。1〜500 文字 |
| AutomaticByRetention.retentionMonths | purgeReason.retentionMonths | 整数 | `kind = AutomaticByRetention` のときのみ存在。ADR-008 §3 で 36 を確定 |

> 注: 本サブマッピングは EventStore の `SuppressionEntryPurged` payload で利用される。Read Model 上では `SuppressionEntryPurged` 適用後の entry は entries 配列から filter で除外され、特定の payload は反映しない。

### Timeline

集約フィールド `timeline` を以下の形でマップとして保存する (`infrastructure/caller.md` の §Timeline と同形式)。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| timeline.createdAt | timeline.createdAt | タイムスタンプ | Firestore 標準のタイムスタンプ。`SuppressionListInitialized` イベント発生時刻で確定し以降変更されない |
| timeline.updatedAt | timeline.updatedAt | タイムスタンプ | Firestore 標準のタイムスタンプ。最後に evolve された SuppressionListEvent の occurredAt |

# 変更履歴

設計に修正が行われた時以下の情報を記載する

- 著者: lihs
- 最終更新: 2026 年 5 月 9 日
- 変更点: 初版作成 (SuppressionList 集約の EventStore および Read Model マッピングを定義。ADR-005 で確定した (caller, channel) 複合鍵識別子と Tombstone Event (ADR-008) を含む)
