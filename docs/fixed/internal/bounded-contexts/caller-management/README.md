# CallerManagement BC

# コンテキスト

crier を利用するアプリケーション (Caller) の登録・編集・アーカイブ・PII 消去・Webhook 通知発信を担う Bounded Context。Caller は ServiceAccountEmail で全 Caller 一意に同定され、認証された Service Account から本 BC を介して `CallerIdentifier` が解決される。

本 BC は **Caller の真のオーナー** であり、Caller の完全状態 (PII / Webhook 設定 / Suspension / Revocation / Archival) を保持する権威集約を持つ。他 BC (Dispatch / Delivery / SuppressionAndOptOut) が必要とする Caller の最小情報は、本 BC が公開する Published Language (`events.md`) を購読する側 BC が `caller-snapshot.md` として projection する。

本 BC は Webhook 通知発信の責務 (`caller-webhook-notify-subscriber`) を内包する。本 Subscriber は他 BC (Dispatch / Delivery) の events を購読して Caller の WebhookURL に外部 HTTP POST 通知するため、本 BC の `acl.md` が他 BC events から Caller 通知 payload への射影を扱う。

# 含む集約

| 集約 | 責務 | 設計書 |
|---|---|---|
| Caller | Active / Suspended / Revoked / Archived のライフサイクル管理、PII / Webhook 設定の保持、PII 消去 (Tombstone) | `caller.md` |

本 BC は単一集約 (フル集約)。他 BC で定義される `caller-snapshot.md` の権威ソースとなる。

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| register-caller | Operator | NoCaller → Active (新規登録) | `../../use-cases/register-caller.md` |
| edit-caller | Operator | Suspend / Resume / Revoke / ConfigureWebhook / ClearWebhook / RotateWebhookSecret | `../../use-cases/edit-caller.md` |
| archive-caller | Caller (本人) | Active / Suspended → Archived (RequestedByCaller) | `../../use-cases/archive-caller.md` |
| operator-archive-caller | Operator | Active / Suspended → Archived (OperatorOverride(note)) | `../../use-cases/operator-archive-caller.md` |
| operator-purge-caller-pii | Operator | Archived 状態の PII を Tombstone Event で消去 (OperatorOverride(note)) | `../../use-cases/operator-purge-caller-pii.md` |
| get-caller | Operator | 識別子で単一取得 (read-only) | `../../use-cases/get-caller.md` |
| search-caller | Operator | Criteria で検索 (read-only) | `../../use-cases/search-caller.md` |

# 対応サービス (ADR-013 §13-3、 1 UC / 1 Subscriber = 1 Cloud Run binary)

cabal package `crier-caller-management` の executable stanza として 10 deployable binary を提供する (cabal target: `crier-caller-management:exe:<binary 名>`)。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-caller-management-uc-register-caller` | Operator | HTTP (PSC + IAM) | POST /admin/callers (新規登録、 NoCaller → Active) | UC: `../../use-cases/register-caller.md` |
| `crier-caller-management-uc-edit-caller` | Operator | HTTP (PSC + IAM) | PATCH /admin/callers/{id} (Suspend / Resume / Revoke / ConfigureWebhook / ClearWebhook / RotateWebhookSecret) | UC: `../../use-cases/edit-caller.md` |
| `crier-caller-management-uc-archive-caller` | Caller (本人) | HTTP (PSC + IAM) | POST /callers/self/archive (本人による archive、 RequestedByCaller) | UC: `../../use-cases/archive-caller.md` |
| `crier-caller-management-uc-operator-archive-caller` | Operator | HTTP (PSC + IAM) | POST /admin/callers/{id}/archive (Operator override archive、 OperatorOverride(note)) | UC: `../../use-cases/operator-archive-caller.md` |
| `crier-caller-management-uc-operator-purge-caller-pii` | Operator | HTTP (PSC + IAM) | POST /admin/callers/{id}/purge-pii (PII 消去、 OperatorOverride(note)、 ADR-008) | UC: `../../use-cases/operator-purge-caller-pii.md` |
| `crier-caller-management-uc-get-caller` | Operator | HTTP (PSC + IAM) | GET /admin/callers/{id} (識別子で単一取得、 read-only) | UC: `../../use-cases/get-caller.md` |
| `crier-caller-management-uc-search-caller` | Operator | HTTP (PSC + IAM) | GET /admin/callers (Criteria 検索、 read-only) | UC: `../../use-cases/search-caller.md` |
| `crier-caller-management-sub-caller-pii-retention-purge` | (内部) | Cloud Scheduler trigger | `CallerArchived` 後 36 ヶ月経過時に PII Tombstone Event を発行 (ADR-008) | Subscriber: `../../subscribers/caller-pii-retention-purge.md` |
| `crier-caller-management-sub-caller-webhook-notify` | (内部) | Pub/Sub `domain-events` 購読 | 他 BC events を Caller 設定済み Webhook URL へ POST 通知 | Subscriber: `../../subscribers/caller-webhook-notify.md` |
| `crier-caller-management-sub-system-automatic-archive` | (内部) | Pub/Sub `domain-events` 購読 (個別 trigger ごとフィルタ) | ADR-007 §2 の trigger 命名規約に従う自動 archive Subscriber 共通フレームワーク。 個別 trigger は別 ADR | Subscriber: `../../subscribers/system-automatic-archive.md` |

> **Note**: 旧 ADR-009 §9-7 の `caller-self-api` (1 UC を 1 サービスで host) / `operator-caller-api` (6 UC を 1 サービスで host) は ADR-013 §13-3 で 1 UC = 1 binary に分割。 全 10 binary は同一 `crier-caller-management.cabal` 内 executable stanza。 `crier-caller-management-uc-archive-caller` のみ Caller 利用者層、 残 6 UC binary は Operator 利用者層 (Cloud Run IAM binding は binary 単位で分離)。

# 対応 Subscriber

本 BC は他 BC events を購読する Subscriber を 1 種、自身の events を起点とする内部 Subscriber を 2 種持つ。

| Subscriber | 種別 | 一次ソース |
|---|---|---|
| `caller-webhook-notify-subscriber` | 他 BC events 購読 (Delivery / Dispatch BC events を Caller の WebhookURL に POST 通知) | `../../subscribers/caller-webhook-notify.md` |
| `caller-pii-retention-purge-subscriber` | Scheduled Job (本 BC events を契機としつつ時間ベース判定で PII を消去、ADR-008) | `../../subscribers/caller-pii-retention-purge.md` |
| `system-automatic-archive-subscriber` | 共通フレームワーク (個別 trigger は別 ADR、MVP 未稼働) | `../../subscribers/system-automatic-archive.md` |

本 BC が発行する events は以下の他 BC / 横断 Subscriber が購読する。

- `audit-log-record-subscriber` (横断インフラ層、全 BC events を監査ログに記録)
- `suppression-list-archive-subscriber` (SuppressionAndOptOut BC、`CallerArchived` を購読し配下 SuppressionList をアーカイブ)
- `opt-out-list-archive-subscriber` (SuppressionAndOptOut BC、`CallerArchived` を購読し配下 OptOutList をアーカイブ)

これら他 BC / 横断側の購読は受信側の責務であり、本 BC の `acl.md` の対象外。

# Published Language (本 BC が公開する events)

| Event | 発生条件 | 主な購読側 |
|---|---|---|
| CallerRegistered | NoCaller → Active (新規登録) | audit-log-record-subscriber |
| CallerSuspended | Active → Suspended | audit-log-record-subscriber |
| CallerResumed | Suspended → Active | audit-log-record-subscriber |
| CallerRevoked | Active / Suspended → Revoked | audit-log-record-subscriber |
| CallerArchived | Active / Suspended → Archived | audit-log-record-subscriber, suppression-list-archive-subscriber, opt-out-list-archive-subscriber |
| CallerPiiPurged | Archived 状態で PII を Tombstone (state は維持) | audit-log-record-subscriber |
| CallerWebhookConfigured | Webhook 設定追加・更新 | audit-log-record-subscriber |
| CallerWebhookCleared | Webhook 設定解除 | audit-log-record-subscriber |
| CallerWebhookSecretRotated | Webhook 署名 secret rotate | audit-log-record-subscriber |

詳細は `events.md` を参照。

> 注: ADR-012 §12-2 で論理モデル準拠 `CallerRegistered` に統一済み。本 BC の events envelope の `eventType` 値も `CallerRegistered` に固定する。旧表記 `CallerInitialized` を採用していた経緯は ADR-012 を参照。

# 論理モデルとの関係

本 BC の Caller 集約は論理モデル (`../../domains/caller.md`) と **完全一致するフル集約** を実装する。差分なし。本 BC は論理モデルをそのまま実装し、独自表現は持たない。論理モデル更新時は本 BC の `caller.md` を同 PR で更新する。

本 BC は Caller の真のオーナーであり、他 BC (Dispatch / Delivery / SuppressionAndOptOut) が参照する `caller-snapshot.md` は本 BC の Published Language (`events.md`) からの projection で構成される。本 BC 自身は他 BC の `caller-snapshot.md` を作る側ではなく、**snapshot を作られる側の権威集約** に相当する。

# 関連 ADR

- ADR-006: Caller アーカイブフロー (Archived 状態 / CallerArchived イベント / ArchiveSource 3 経路)
- ADR-007: SystemAutomatic 経路の trigger 命名規約 (本 BC の `system-automatic-archive-subscriber` の共通フレームワーク)
- ADR-008: PII 消去フロー (CallerPiiPurged Tombstone Event / PurgeReason / 36 ヶ月の自動消去)
- ADR-009 §9-7: 6 BC とサービス分解 (本 BC を 5 サービスで構成: `caller-self-api` / `operator-caller-api` / `caller-pii-retention-purge-subscriber` / `caller-webhook-notify-subscriber` / `system-automatic-archive-subscriber`)
- ADR-010 §10-2: BC ごとモデル独立 (本 BC は論理モデル一致だが独立 package `crier-caller-management-domain` として実装)
- ADR-010 §10-3: Shared Kernel の範囲 (`PurgeReason` は本 BC 固有のため Shared Kernel に含めない)
- ADR-010 §10-4: Published Language + 受信 BC ACL ルール (本 BC の `caller-webhook-notify-subscriber` は他 BC events を購読する受信側として ACL を持つ)
- ADR-010 §10-5: 依存方向ルール (`送信BC.events ← 受信BC.acl ← 受信BC.domain`)
- ADR-012 §12-2: BC 設計書を論理モデル準拠 `CallerRegistered` に統一 (旧 `CallerInitialized` を rename)

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

| 利用箇所 | Shared Kernel 型 | 一次ソース |
|---|---|---|
| CallerIdentifier の基底 | `Identifier` | `../_shared-kernel/identifier.md` |
| timeline / occurredAt / archivedAt / suspendedAt / revokedAt / purgedAt フィールド | `Instant` / `Timeline` | `../_shared-kernel/instant-and-timeline.md` |
| Webhook 通知のチャネル別フィルタリング | `Channel` | `../_shared-kernel/channel.md` |
| 入力検証エラー (`CallerIdentifier.from` / `ServiceAccountEmail.from` / `WebhookURL.from` / `WebhookSigningSecret.from` 等) | `ValidationError` | `../_shared-kernel/validation-error.md` |

`I18nMap` / `Language` / `Timezone` は本 BC 集約の直接フィールドには登場しないため使用しない。

## 本 BC 独自定義 (Shared Kernel に含めない)

| 概念 | 理由 | 一次ソース |
|---|---|---|
| `PurgeReason` (`OperatorOverride(note)` / `AutomaticByRetention(retentionMonths)`) | variant が本 BC の PII 消去文脈に固有 (ADR-008、ADR-010 §10-3) | `caller.md` § PII 消去理由 |
| `ArchiveSource` (`RequestedByCaller` / `OperatorOverride(note)` / `SystemAutomatic(trigger)`) | variant が本 BC の Archive 文脈に固有 (ADR-006) | `caller.md` § アーカイブ起点 |
| `CallerState` / `CallerStatePhase` / `CallerCommand` / `CallerEvent` / `CallerDecideError` | 集約状態・コマンド・イベント型は §10-3 により BC ごと独自定義 | `caller.md` / `events.md` |

# ファイル構成

```
caller-management/
├── README.md          本ファイル
├── caller.md          Caller 集約 (フル集約、論理モデル一致)
├── events.md          Published Language
├── acl.md             他 BC events → Caller 通知 payload への射影 (caller-webhook-notify-subscriber)
└── repositories.md    CallerEventStore / CallerReadRepository port
```
