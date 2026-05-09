# 呼び出し元

# 対応集約

- 呼び出し元 (Caller)

# 利用する永続化ストアプラットフォーム

Firestore (Native mode)

Pure Event Sourcing + CQRS を採用するため、本集約は **EventStore (Write 側)** と **Read Model / projection (Read 側)** の 2 系統を Firestore 上に並置する。両者で同じ document を共有しない。

加えて、`serviceAccountEmail` の「全 Caller にわたって一意」制約を Firestore native の unique index 不在下で実現するため、**SA email インデックスコレクション** を Read Model と同じ Firestore 上に補助的に保有する。

WebhookSigningSecret は機密値のため、Firestore に保存する直前に Cloud KMS を用いた **envelope encryption (KEK / DEK 二段方式)** で保護する。

# キー設計（キー設計が必要なプラットフォームの場合にのみ記載する）

ADR-001「通知基盤 crier のベースアーキテクチャ」で確定したコレクションパス設計に従う。Firestore は document ID をキーとして自然に持つが、collection パスの規約はドメイン横断で一意でなければならないため明示する。

## EventStore (Write 側)

```
/aggregates/Caller/{callerIdentifier}/events/{seq}
```

- `aggregateType` セグメント: 集約名 `Caller` を固定値で使用
- `aggregateId` セグメント: `CallerIdentifier.value` (ULID 26 文字)
- `seq` セグメント: 0 始まりの append 順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (時系列順のクエリで自然順序ソートが可能)
- 楽観的並行制御: `expectedVersion` を events サブコレクションの現在の document 件数と Firestore トランザクション内で照合

## Read Model (Read 側)

```
/callers/{callerIdentifier}
```

- document ID: `CallerIdentifier.value` (ULID 26 文字)
- 各 CallerState variant (`Active` / `Suspended` / `Revoked` / `Archived`) は同一 collection 配下に保存し、`state.phase` フィールドで variant を識別する
- `NoCaller` は projection が存在しないため Read Model に到達しない (`CallerRegistered` イベントを起点に projection 開始)

## SA email インデックス (一意制約用補助コレクション)

```
/callerServiceAccountIndex/{normalizedServiceAccountEmail}
```

- document ID: `ServiceAccountEmail.equals` の正規化規則に従って正規化した email 文字列 (Service Account email は仕様上すべて小文字英数字とハイフンで構成されるため、正規化は trim + 全文字小文字化に留まる)
- 本 collection の document が「`serviceAccountEmail` がいずれかの Caller に紐付いている」事実を表現する
- Register コマンドの永続化は Firestore トランザクション内で「index document 作成 (作成不可なら一意制約違反として trap) + EventStore append + Read Model upsert」を atomic に実行することで一意性を担保する
- Revoke および Archive は `Caller` を終端化するが、`serviceAccountEmail` の再利用は許可しないため index document は削除しない (新規 SA email を別途発行することで再加入する)
- ただし `CallerPiiPurged` (ADR-008) が発生した場合、`/callerServiceAccountIndex/{normalizedServiceAccountEmail}` document を完全削除する。Purge 後の Caller の `serviceAccountEmail` は `<purged>` マーカーに置換されるため、index document を残しても突合不可能となるため

# 制約

- **ユニーク**: `serviceAccountEmail` を全 Caller にわたって一意とする。`/callerServiceAccountIndex/{normalizedServiceAccountEmail}` collection の document ID 一意性を Firestore トランザクション内で利用して保証する。
- **WebhookSigningSecret の暗号化**: Firestore に保存する `signingSecret` フィールドは平文で保持しない。Cloud KMS の KEK で wrap した DEK と、その DEK で暗号化した secret 本体 (ciphertext) を組み合わせた envelope encryption 形式で保存する (詳細は「マッピング §共通サブマッピング §WebhookConfiguration」参照)。
- **不変フィールド**: `identifier` および `serviceAccountEmail` は `CallerRegistered` イベント以降変更されない。Firestore トランザクションでこれらフィールドを上書きする経路は projection 側に存在しない (Subscriber は append-only で更新する)。
- **読み取り専用フィールドの伝播**: `timeline.createdAt` は `CallerRegistered` 時点の値を維持し、それ以降のイベントでは `timeline.updatedAt` のみが更新される。

# マッピング

集約のドメインモデル表現と永続化ストア上の値のマッピング表を記載する。

EventStore 側はイベント列のマッピング、Read Model 側は集約スナップショットのマッピング、SA email インデックス側は一意制約用 document のマッピングを並置する。CallerFields (identifier / serviceAccountEmail / webhook / timeline) は CallerState の `Active` / `Suspended` / `Revoked` / `Archived` の 4 variant 共通フィールドのため、Read Model document のトップレベルに展開し、variant 固有フィールド (suspension / revocation / archival) のみ `state.payload` 配下に格納する。共通部品 (`state.payload` / `webhook` / `WebhookConfiguration` / `ArchiveSource` / `Timeline`) は末尾の「共通サブマッピング」節で 1 度だけ定義し、本表からそこを参照する。

## EventStore マッピング

events サブコレクション配下の 1 document = 1 CallerEvent。集約のスナップショット保存は行わず、`load` 時に全 events を `evolve` で復元する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (シーケンス番号) | seq | 整数 | document ID。0 始まりの append 順序 |
| (集約バージョン) | version | 整数 | append 完了後の集約バージョン (= seq + 1)。`expectedVersion` 検証は events サブコレクションの document 件数を用いる |
| CallerEvent variant 名 | type | 文字列 | `CallerRegistered` / `CallerSuspended` / `CallerResumed` / `CallerRevoked` / `CallerArchived` / `CallerPiiPurged` / `CallerWebhookConfigured` / `CallerWebhookCleared` / `CallerWebhookSecretRotated` |
| イベント発生時刻 | occurredAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| イベント本体 | payload | マップ | variant ごとに保持フィールドが異なる。`CallerRegistered` は serviceAccountEmail と webhook (共通サブマッピング §webhook を準用)、`CallerSuspended` は reason (0..1)、`CallerArchived` は source (共通サブマッピング §ArchiveSource)、`CallerPiiPurged` は purgeReason (共通サブマッピング §PurgeReason)、`CallerWebhookConfigured` は configuration (共通サブマッピング §WebhookConfiguration)、`CallerWebhookSecretRotated` は newSecret (共通サブマッピング §WebhookConfiguration の signingSecret 部分のみ)、`CallerResumed` / `CallerRevoked` / `CallerWebhookCleared` は空 |

> 注: `CallerRegistered` の payload に格納する webhook の保存形式は、後述の Read Model 側 webhook マッピングと同一スキーマを用いる。WebhookSigningSecret の envelope encryption は EventStore の payload にも同じ形で適用する (event は履歴のため、再生時にも復号できる必要がある)。

## Read Model マッピング

`/callers/{callerIdentifier}` 配下に集約スナップショットを保存する。`state.phase` で variant を識別する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| identifier.value | (document ID) | 文字列 | ULID。document ID として直接使用 |
| serviceAccountEmail.value | serviceAccountEmail | 文字列 | 正規化前の元の値を保存 (equals 比較は正規化済みの値同士で行う仕様)。`CallerPiiPurged` 適用後は `purged@purged.iam.gserviceaccount.com` の sentinel 値が保存される (ADR-008) |
| webhook | webhook | マップ | 共通サブマッピング §webhook 参照 |
| state | state | マップ | 共通サブマッピング §state.phase + state.payload 参照 |
| timeline | timeline | マップ | 共通サブマッピング §Timeline 参照 |

## SA email インデックス マッピング

`/callerServiceAccountIndex/{normalizedServiceAccountEmail}` 配下の 1 document = 「特定 SA email がいずれかの Caller に紐付いている」事実を表す。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| serviceAccountEmail (正規化済み) | (document ID) | 文字列 | 正規化規則: trim + 全文字小文字化。SA email の文字集合は仕様上すべて小文字英数字 + ハイフン + ドット + `@` + `iam.gserviceaccount.com` のため正規化はほぼ恒等変換となるが、防御的に小文字化を適用する |
| identifier.value | caller | 文字列 | この SA email を保有する Caller の `CallerIdentifier.value` (ULID) |
| (リンク確立時刻) | linkedAt | タイムスタンプ | `CallerRegistered` イベントの occurredAt |

## 共通サブマッピング

variant 横断で共通に使用する部品を以下に定義する。EventStore 側 payload と Read Model 側の双方から参照する。

### state (`state.phase` + `state.payload`)

CallerState を tagged document 形式で保存する。`phase` で variant を識別し、variant 固有フィールド (Active には固有フィールドが存在しない) を `payload` 配下に格納する。検索 (`Criteria.phase`) は `state.phase` フィールドに対する where 句で実現する。

`state.phase` の取りうる値:

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| state (variant 識別子) | state.phase | 文字列 | CallerStatePhase 物理名のいずれか (`Active` / `Suspended` / `Revoked` / `Archived`)。`NoCaller` は Read Model に到達しない |
| state (variant payload) | state.payload | マップ | variant 固有フィールド。phase ごとの内訳は次表 |

`state.payload` の内訳 (phase ごとの保持フィールド):

| state.phase | state.payload 配下のフィールド | 型 | 備考 |
| - | - | - | - |
| Active | (空) | マップ | variant 固有フィールドなし。CallerFields はトップレベルに保存される |
| Suspended | suspension.suspendedAt (タイムスタンプ), suspension.reason (文字列, 0..1) | マップ | reason は 1〜500 文字 |
| Revoked | revocation.revokedAt (タイムスタンプ) | マップ | |
| Archived | archival.archivedAt (タイムスタンプ), archival.source (マップ) | マップ | `archival.source` は共通サブマッピング §ArchiveSource を参照 |

### webhook (`webhook.kind` + `webhook.configuration`)

CallerWebhook を tagged document 形式で保存する。`kind` で variant を識別し、`Enabled` のときのみ `configuration` サブマップを持つ。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| webhook (variant 識別子) | webhook.kind | 文字列 | `Disabled` または `Enabled` |
| webhook.configuration (Enabled 時のみ) | webhook.configuration | マップ | 共通サブマッピング §WebhookConfiguration 参照 |

### WebhookConfiguration

WebhookConfiguration の `url` と `signingSecret` の組を以下のサブマップで保存する。`signingSecret` は envelope encryption (Cloud KMS の KEK で wrap した DEK + DEK で暗号化した secret 本体) によって保護する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| url.value | url | 文字列 | 平文で保存 (機密値ではない)。HTTPS URL のみ |
| signingSecret.value | signingSecret.ciphertext | 文字列 | DEK で暗号化された secret の ciphertext を base64 で表現 |
| (DEK の wrap 値) | signingSecret.wrappedDek | 文字列 | Cloud KMS の KEK で wrap された DEK を base64 で表現 |
| (KEK のリソース名) | signingSecret.kekResource | 文字列 | Cloud KMS の KEK resource name (`projects/{project}/locations/{location}/keyRings/{keyring}/cryptoKeys/{key}`) |
| (KEK のバージョン) | signingSecret.kekVersion | 整数 | KEK rotation の追跡用。1 始まり |
| (暗号化アルゴリズム識別子) | signingSecret.algorithm | 文字列 | DEK の暗号化アルゴリズム (例: `AES-256-GCM`)。将来のアルゴリズム移行時に判別可能とする |
| (DEK 暗号化時の nonce/IV) | signingSecret.nonce | 文字列 | AES-GCM 等で必要な nonce / IV を base64 で表現 |

> 注: `RotateWebhookSecret` コマンドはこのサブマップ全体 (ciphertext / wrappedDek / nonce) を再生成して差し替える。`url` は維持される。`webhook.kind = Disabled` のときは `webhook.configuration` フィールド自体を持たない (null としても保存しない)。

### ArchiveSource

`ArchiveSource` を tagged document 形式で保存する。`kind` で variant を識別し、variant 固有フィールドを同マップ配下に併置する (RequestedByCaller には固有フィールドが存在しない)。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| ArchiveSource (variant 識別子) | source.kind | 文字列 | `RequestedByCaller` / `OperatorOverride` / `SystemAutomatic` のいずれか |
| OperatorOverride.note | source.note | 文字列 | `kind = OperatorOverride` のときのみ存在。1〜500 文字 |
| SystemAutomatic.trigger | source.trigger | 文字列 | `kind = SystemAutomatic` のときのみ存在。1〜200 文字。機械可読な短い識別子 (例: `bounce_rate_exceeded`、`inactive_36months`) |

> 注: `kind = RequestedByCaller` のときは `source` マップに `kind` フィールドのみが存在し、`note` および `trigger` フィールドは保存しない (null としても保存しない)。本サブマッピングは EventStore の `CallerArchived` payload と Read Model の `state.payload.archival.source` の双方から参照する。

### PurgeReason

`PurgeReason` を tagged document 形式で保存する (ADR-008)。`kind` で variant を識別し、variant 固有フィールドを同マップ配下に併置する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| PurgeReason (variant 識別子) | purgeReason.kind | 文字列 | `OperatorOverride` または `AutomaticByRetention` |
| OperatorOverride.note | purgeReason.note | 文字列 | `kind = OperatorOverride` のときのみ存在。1〜500 文字 |
| AutomaticByRetention.retentionMonths | purgeReason.retentionMonths | 整数 | `kind = AutomaticByRetention` のときのみ存在。ADR-008 §3 で 36 を確定 |

> 注: 本サブマッピングは EventStore の `CallerPiiPurged` / `SuppressionEntryPurged` / `OptOutEntryPurged` payload で共通利用される。Read Model 上では `CallerPiiPurged` 適用後の Caller には特定の payload を反映しない (PII フィールドのマスクのみが反映される)。

### Timeline

集約フィールド `timeline` を以下の形でマップとして保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| timeline.createdAt | timeline.createdAt | タイムスタンプ | Firestore 標準のタイムスタンプ。`CallerRegistered` イベント発生時刻で確定し以降変更されない |
| timeline.updatedAt | timeline.updatedAt | タイムスタンプ | Firestore 標準のタイムスタンプ。最後に evolve された CallerEvent の occurredAt |

# 変更履歴

設計に修正が行われた時以下の情報を記載する

- 著者: lihs
- 最終更新: 2026 年 5 月 9 日
- 変更点:
  - 2026-05-08 初版作成 (Caller 集約の EventStore / Read Model / SA email index の 3 系統マッピングを定義。WebhookSigningSecret は envelope encryption で保護)
  - 2026-05-09 ADR-006 反映: Archived 状態の Read Model マッピング追加。`state.payload.archival` (archivedAt + source) および共通サブマッピング §ArchiveSource を追加。CallerArchived イベントの EventStore payload マッピングを追記
  - 2026-05-09 ADR-008 反映: `CallerPiiPurged` イベントの EventStore payload マッピング追加。Purge 後の `serviceAccountEmail` sentinel 値および `/callerServiceAccountIndex` document 削除規則を追記。共通サブマッピング §PurgeReason を追加
