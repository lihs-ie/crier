# Events (Published Language)

# コンテキスト

- CallerManagement BC が公開する DomainEvent の仕様
- 他 BC および横断 Subscriber が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる
- 本 BC は Caller の真のオーナーであり、本 events は他 BC の `caller-snapshot.md` が projection するソース

# DomainEvent 一覧

| Event | 発生条件 | 主な引数 | 購読側 |
|---|---|---|---|
| CallerRegistered | NoCaller → Active (新規登録、Active 化) | identifier / serviceAccountEmail / webhook (CallerWebhook) / occurredAt | audit-log-record-subscriber |
| CallerSuspended | Active → Suspended | identifier / reason (0..1、1〜500 文字) / occurredAt | audit-log-record-subscriber |
| CallerResumed | Suspended → Active | identifier / occurredAt | audit-log-record-subscriber |
| CallerRevoked | Active / Suspended → Revoked | identifier / occurredAt | audit-log-record-subscriber |
| CallerArchived | Active / Suspended → Archived | identifier / source (ArchiveSource) / occurredAt | audit-log-record-subscriber, suppression-list-archive-subscriber, opt-out-list-archive-subscriber |
| CallerPiiPurged | Archived 状態の PII を Tombstone (state は維持) | identifier / purgeReason (PurgeReason) / occurredAt | audit-log-record-subscriber |
| CallerWebhookConfigured | Webhook 設定追加・更新 | identifier / configuration (WebhookConfiguration) / occurredAt | audit-log-record-subscriber |
| CallerWebhookCleared | Webhook 設定解除 | identifier / occurredAt | audit-log-record-subscriber |
| CallerWebhookSecretRotated | Webhook 署名 secret rotate (URL は維持) | identifier / newSecret (WebhookSigningSecret) / occurredAt | audit-log-record-subscriber |

論理モデル (`../../domains/events.md` § CallerEvent) と整合。本 BC の Published Language では論理モデルに準拠し `CallerRegistered` を採用する。本 BC の events envelope の `eventType` 値は `CallerRegistered` に固定する (ADR-012 §12-2 で論理モデル準拠 CallerRegistered に統一済み)。

# 共通エンベロープ

すべての DomainEvent は以下の共通フィールドを持つ envelope に包んで発行する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー |
| aggregateIdentifier | 集約識別子 | CallerIdentifier | 1 | |
| aggregateType | 集約種別 | 文字列 | 1 | 固定値 `Caller` |
| sequenceNumber | 集約内連番 | 整数 | 1 | 1 起点、楽観的並行制御に使用 |
| eventType | イベント種別 | 文字列 | 1 | 例: `CallerRegistered` / `CallerArchived` / `CallerPiiPurged` |
| occurredAt | 発生時刻 | Instant | 1 | UTC |
| eventVersion | イベントバージョン | 整数 | 1 | 1 以上、スキーマ進化用、初期値は 1 |
| payload | ペイロード | (各 Event 固有の引数) | 1 | 上記 Event 一覧の引数 |

# PII の取り扱い

本 BC が公開する events のうち、以下は PII を payload に含む。購読側はマスキング・暗号化責務を負う。

| Event | PII フィールド | 取り扱い |
|---|---|---|
| CallerRegistered | serviceAccountEmail, webhook.configuration.url, webhook.configuration.signingSecret | EventStore 上は暗号化または KMS 管理が必要 (実装詳細)。AuditLogger は `WebhookSigningSecret.masked()` (`***`) で記録 |
| CallerWebhookConfigured | configuration.url, configuration.signingSecret | 同上 |
| CallerWebhookSecretRotated | newSecret | 同上 |
| CallerArchived | source.note (`OperatorOverride` の場合) | note は平文保持 (運用記録としての性質、機微情報は operator 責任で除外) |
| CallerPiiPurged | purgeReason.note (`OperatorOverride` の場合) | note は平文保持 (裁判所命令 / インシデント ID 等) |

`CallerPiiPurged` は Tombstone Event であり、`evolve` 適用後の集約状態では `serviceAccountEmail` が sentinel 値 (`purged@purged.iam.gserviceaccount.com`) に、`webhook` が `Disabled` に reduce される (ADR-008)。元 PII を含む過去 events (`CallerRegistered` / `CallerWebhookConfigured` / `CallerWebhookSecretRotated`) は EventStore に append-only で残存するが、状態再構成および ReadModel projection からは PII が現れない。

> 注: ADR-012 §12-2 で論理モデル準拠 `CallerRegistered` に統一済み。旧表記 `CallerInitialized` を採用していた経緯は ADR-012 を参照。

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする。
- optional フィールドの追加は非破壊。
- enum variant の追加は非破壊 (購読側は未知 variant を `Unknown` として扱える設計を要求)。
- payload 構造の意味変更 (例: 同名フィールドの単位変更) は破壊的変更。
- `ArchiveSource` / `PurgeReason` の variant 追加は非破壊だが、本 BC 独自定義のため Shared Kernel 経由ではなく本 BC events envelope の payload schema として固定する。

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する (ADR-010 §後続項目)。

# 内部 ACL からの参照

本 BC events を購読する他 BC / 横断 Subscriber の翻訳ルールは、購読側の責務として購読側 BC の `acl.md` または subscribers 仕様で扱う。本 BC の events 自体には他 BC への参照は含めない。

| 購読側 | 購読 events | 翻訳の責務 |
|---|---|---|
| audit-log-record-subscriber (横断) | 全 CallerEvent | 監査ログ記録 (PII は masked、`subscribers/audit-log-record.md`) |
| suppression-list-archive-subscriber (SuppressionAndOptOut BC) | CallerArchived のみ | 配下 SuppressionList に `ArchiveList` コマンドを連鎖 (`../suppression-and-opt-out/acl.md` で翻訳ルールを記述) |
| opt-out-list-archive-subscriber (SuppressionAndOptOut BC) | CallerArchived のみ | 配下 OptOutList に `ArchiveList` コマンドを連鎖 (同上) |
| Dispatch BC `caller-snapshot` projection | CallerRegistered / CallerSuspended / CallerResumed / CallerRevoked / CallerArchived / CallerWebhookConfigured / CallerWebhookCleared / CallerWebhookSecretRotated / CallerPiiPurged | 送信権限判定 (Active 状態フラグ + WebhookSigningSecret ハッシュ) への射影 (`../dispatch/caller-snapshot.md` で射影ルールを記述) |
| Delivery BC `caller-snapshot` projection | CallerRegistered / CallerWebhookConfigured / CallerWebhookCleared / CallerWebhookSecretRotated / CallerPiiPurged / CallerArchived | 通知発信用 WebhookURL への射影 (`../delivery/caller-snapshot.md` で射影ルールを記述) |

> 注: `caller-webhook-notify-subscriber` (本 BC 帰属) は他 BC events を購読し Caller の WebhookURL に POST 通知する責務を持つ。これは本 BC events ではなく **他 BC events から本 BC モデル (Caller) への射影** であり、本 BC の `acl.md` で翻訳ルールを記述する。

# 関連

- ADR-006: CallerArchived / ArchiveSource の追加
- ADR-007: SystemAutomatic 経路の trigger 命名規約
- ADR-008: CallerPiiPurged / PurgeReason の追加 (Tombstone Event)
- ADR-009 §9-7: 本 BC のサービス棚卸し
- ADR-010 §10-4: Published Language + 受信 BC ACL ルール
- ADR-012 §12-2: BC 設計書を論理モデル準拠 `CallerRegistered` に統一 (旧 `CallerInitialized` を rename)
- 論理モデル: `../../domains/events.md` § CallerEvent
- 本 BC 集約: `caller.md`
