# ACL (外部プロバイダ payload → 内部正規化 events)

# コンテキスト

本ファイルは WebhookIngestion BC が担う **外部 ACL** (Anti-Corruption Layer) の翻訳ルールを記述する。本 BC は外部プロバイダ (SendGrid / Plivo) の Webhook payload を Crier 内部の正規化 events に翻訳する責務を持つ唯一の BC である (ADR-010 §10-4)。

# 「外部 ACL」と「内部 ACL」の用語区別

DDD の Anti-Corruption Layer (ACL) は「翻訳されるモデル境界の両側がどこにあるか」によって 2 種類に分かれる。本プロジェクトでは `bounded-contexts/README.md` で確定された分類に従い、以下の通り区別する。

| 用語 | 対象境界 | 翻訳の方向 | 設計書の所在 |
|---|---|---|---|
| **外部 ACL** | 外部プロバイダ ↔ 内部システム | プロバイダ payload → 内部正規化 events | 本ファイル (本 BC `acl.md`) および一次ソース `../../acl/message/{email,sms,line,push,slack}.md` |
| **内部 ACL** | BC ↔ BC | 他 BC の Published Language → 自 BC モデル | 各 BC の `acl.md` (Dispatch / Delivery / CallerManagement / SuppressionAndOptOut の `acl.md`) |

両者とも DDD の Anti-Corruption Layer パターンの実装だが、翻訳対象が異なる。

本 BC は **外部 ACL の責務を担う**。本 BC は他 BC が公開する Published Language (`crier-{bc}-events`) を購読しないため、内部 ACL は持たない。

ADR-010 §10-4 の「BC 境界を跨ぐ場合の依存方向 `送信BC.events ← 受信BC.acl ← 受信BC.domain`」のうち、本 BC は「送信 BC」(自 BC の events を他 BC へ提供する側) として機能し、「受信 BC」としての役割は持たない。

# 翻訳責務の境界

本 BC が翻訳するもの:

- SendGrid Event Webhook の payload (一次ソース: `../../acl/message/email.md` §2 + ADR-003 §4) を `EmailWebhookEvent` の variant に翻訳
- Plivo Status Callback の payload (一次ソース: ADR-004 §4 / §5) を `SmsWebhookEvent` の variant に翻訳

本 BC が翻訳しないもの:

- 内部正規化 events から Message 集約コマンドへの翻訳 (handle-provider-webhook UC の責務、`../../use-cases/handle-provider-webhook.md`)
- バウンス分類 (HardBounce / SoftBounce) の判定 (`SuppressionListUpdater` Subscriber の責務、SuppressionAndOptOut BC、ADR-003 §8 / ADR-004 §8 のマッピングを参照)
- 集約コマンドへの翻訳 (各 BC の `domain.md` Decider の責務)

# Email 経路: SendGrid event → 内部 EmailWebhookEvent variant

一次ソース: `../../acl/message/email.md` §2、ADR-003 §4 / §6。本ファイルは本 BC のスコープ (受信 → 正規化 → publish の前段) に絞った要約。

## variant 翻訳表

| SendGrid `event` | 補助条件 | 翻訳先 internal variant | 備考 |
|---|---|---|---|
| `delivered` | (なし) | `EmailDelivered` | Sent → Delivered の駆動シグナル |
| `bounce` | `type = "bounce"` または `type = "blocked"` | `EmailBounced` | `type` を `bounceClassification` に、`reason` を `reason` にそのまま伝搬 |
| `open` | (なし) | `EmailOpened` | Delivered → Read の駆動シグナル |
| `click` | (なし) | `EmailClicked` | Delivered / Read → Clicked の駆動シグナル。`url` を `clickedUrl` に伝搬 |
| `spamreport` | (なし) | `EmailSpamReported` | Message の状態遷移とは独立に SuppressionList への登録を駆動するシグナル |
| `processed` / `deferred` / `dropped` / `group_unsubscribe` / `unsubscribe` | (なし) | (翻訳しない、`email-webhook-receiver` で破棄) | ADR-003 §4 で未購読と確定 |
| 上記以外の未知 variant | (なし) | (翻訳しない、`email-webhook-receiver` で破棄、AuditLogger に `unknown_variant` で記録) | プロバイダの将来追加 variant に対する保守的扱い |

## payload フィールド対応

| 内部正規化 events のフィールド | SendGrid Event Webhook payload | 変換規則 |
|---|---|---|
| `messageIdentifier` (MessageIdentifier、0..1) | `event[].custom_args.messageIdentifier` | `Identifier.from` で復元。形式違反時は `ValidationError` (FormatViolation) として AuditLogger に記録、当該 event を破棄 |
| `providerMessage.value` | `event[].sg_message_id` | そのまま設定 |
| `providerMessage.provider` | (固定値 `SendGrid`) | リクエスト由来でなく本 BC が生成 |
| `address` | `event[].email` | そのまま設定 |
| `occurredAt` | `event[].timestamp` | Unix epoch 秒 → `Instant` (`Shared Kernel`) に変換 |
| `bounceClassification` (EmailBounced のみ) | `event[].type` | そのまま設定 |
| `reason` (EmailBounced のみ) | `event[].reason` | そのまま設定 |
| `clickedUrl` (EmailClicked のみ) | `event[].url` | そのまま設定 |

## エンベロープ側のフィールド生成

| 共通エンベロープのフィールド | 生成元 |
|---|---|
| `eventIdentifier` | 本 BC が `EventIdentifier.generate` で発行 |
| `eventType` | variant 名 (`EmailDelivered` / `EmailBounced` / ...) |
| `channel` | 固定値 `Email` (`Shared Kernel` の `Channel` variant) |
| `occurredAt` | variant payload の `occurredAt` と同値 |
| `receivedAt` | `email-webhook-receiver` が SendGrid から受信した時刻 (`Instant.now`) |

# SMS 経路: Plivo Status → 内部 SmsWebhookEvent variant

一次ソース: ADR-004 §4 / §5。`../../acl/message/sms.md` は現状 Twilio 仕様で書かれているが、ADR-004 で SMS プロバイダーは Plivo に確定済みのため、本ファイルは ADR-004 を直接の一次ソースとする。

## variant 翻訳表

| Plivo `Status` | 補助条件 | 翻訳先 internal variant | 備考 |
|---|---|---|---|
| `delivered` | (なし) | `SmsDelivered` | Sent → Delivered の駆動シグナル |
| `undelivered` | (なし) | `SmsBounced` | キャリア側で配送できなかったケース。`failureKind = "undelivered"` を payload に保持 |
| `failed` | (なし) | `SmsBounced` | Plivo 内部での永続失敗。`failureKind = "failed"` を payload に保持。`ErrorCode` を `errorCode` に伝搬 |
| `queued` / `sending` / `sent` | (なし) | (翻訳しない、`sms-webhook-receiver` で破棄) | 中間ステータス。ADR-004 §5 で「送信 API レスポンス受信時点で Sent 確定済みのため重複防止」と確定 |
| `read` | (なし) | (翻訳しない、`sms-webhook-receiver` で破棄) | WhatsApp 等のリッチチャネル限定。SMS では到達しない |
| 上記以外の未知 Status | (なし) | (翻訳しない、`sms-webhook-receiver` で破棄、AuditLogger に `unknown_variant` で記録) | プロバイダの将来追加 Status に対する保守的扱い |

## payload フィールド対応

| 内部正規化 events のフィールド | Plivo Status Callback payload | 変換規則 |
|---|---|---|
| `messageIdentifier` (MessageIdentifier、0..1) | StatusCallback URL のクエリパラメータ `messageIdentifier` | `Identifier.from` で復元。形式違反時は `ValidationError` (FormatViolation) として AuditLogger に記録、当該 event を破棄 |
| `providerMessage.value` | `MessageUUID` (form param) | そのまま設定 |
| `providerMessage.provider` | (固定値 `Plivo`) | リクエスト由来でなく本 BC が生成 |
| `address` | `To` (form param、E.164) | そのまま設定 |
| `occurredAt` | (受信時刻で代用) | `Instant.now` で生成。Plivo Status Callback 自体は payload に明示的な timestamp を持たない |
| `failureKind` (SmsBounced のみ) | `Status` (form param、`undelivered` または `failed`) | そのまま設定 |
| `errorCode` (SmsBounced のみ) | `ErrorCode` (form param) | そのまま設定 (存在する場合のみ) |

## エンベロープ側のフィールド生成

| 共通エンベロープのフィールド | 生成元 |
|---|---|
| `eventIdentifier` | 本 BC が `EventIdentifier.generate` で発行 |
| `eventType` | variant 名 (`SmsDelivered` / `SmsBounced`) |
| `channel` | 固定値 `SMS` (`Shared Kernel` の `Channel` variant) |
| `occurredAt` | variant payload の `occurredAt` と同値 (受信時刻) |
| `receivedAt` | `sms-webhook-receiver` が Plivo から受信した時刻 (`Instant.now`)。`occurredAt` と同値となる |

# 翻訳の前段で行う検証

本 BC は翻訳に先立ち、以下の順序で検証を行う。検証失敗時は `ValidationError` (`Shared Kernel`) として表現し、`email-webhook-receiver` / `sms-webhook-receiver` の HTTP 応答 (401 / 400) で表出する (詳細は `email-webhook-payload.md` / `sms-webhook-payload.md` のレスポンス節)。

| 検証 | 対象 | 失敗時の扱い |
|---|---|---|
| 署名検証 (Email: ECDSA、SMS: HMAC-SHA256) | リクエスト全体 | HTTP 401 Unauthorized、Pub/Sub publish なし |
| タイムスタンプ / Nonce 検証 (再生攻撃防止) | ヘッダ / Nonce | HTTP 401 Unauthorized、同上 |
| Content-Type / 形式検証 (JSON / form) | リクエストボディ | HTTP 400 Bad Request、AuditLogger に記録 |
| 必須フィールド検証 (`event` / `Status` / `sg_message_id` / `MessageUUID`) | 各 variant の必須フィールド | HTTP 400 Bad Request、AuditLogger に記録 |
| 購読対象 variant 判定 | `event` / `Status` の値 | 対象外なら HTTP 200 OK + Pub/Sub publish なし |

# 翻訳の振る舞い (本 BC の API)

本 BC の `acl/` package は以下の翻訳関数群を提供する。これらは pure な関数として本 BC の `domain/` (translation 用 VO のみを含む) と組み合わせて呼び出される。

| 機能名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| 翻訳 (Email) | SendGrid event 配列要素 1 件分の生データ | EmailWebhookEvent の variant のいずれか、または `ValidationError` | ファクトリ | 必須フィールドが揃っている | エンベロープと payload を構築 | `event` の値で variant を決定し、payload フィールドを上記対応表に従って詰める |
| 翻訳 (SMS) | Plivo Status Callback の form params | SmsWebhookEvent の variant のいずれか、または `ValidationError` | ファクトリ | 必須フィールドが揃っている | エンベロープと payload を構築 | `Status` の値で variant を決定し、payload フィールドを上記対応表に従って詰める |
| variant 判定 (Email) | SendGrid `event` 文字列 | 購読対象 variant か否か (真偽値) | クエリ | - | - | 購読対象 variant のホワイトリストとの照合 |
| variant 判定 (SMS) | Plivo `Status` 文字列 | 購読対象 variant か否か (真偽値) | クエリ | - | - | 同上 |

# 将来チャネル (LINE / Slack / Push) の扱い

ADR-009 §9-7 / ADR-010 §10-4 で本 BC のサービス棚卸しは現時点では Email / SMS の 2 チャネル分のみ。LINE / Slack / Push の Webhook 受信は以下の方針。

- LINE / Slack: 専用 ADR (LINE 専用 ADR / Slack 専用 ADR、いずれも未起票) 確定後に本 BC へ受信エンドポイント (`line-webhook-receiver` / `slack-webhook-receiver`) と translation 関数を追加する想定。一次ソースは `../../acl/message/line.md` / `../../acl/message/slack.md` の Webhook 節。
- Push (FCM / APNs): 公式の配信ステータス Webhook を提供しないため、本 BC に受信エンドポイントは設置されない (`../../acl/message/push.md` 「Webhook 受信エンドポイントの非設置」 節参照)。

これらが追加されるタイミングで `normalized-events.md` の variant 表と本ファイルの翻訳表を拡張する。

# 関連

- ADR-010 §10-4 (Published Language + 受信 BC ACL ルール、本 BC のみ「外部 ACL」を扱う旨)
- ADR-010 §10-5 (依存方向ルール、`crier-webhook-ingestion-acl` は外部プロバイダ payload を取り扱う唯一の package)
- ADR-003 §4 / §5 / §6 (Email Webhook の購読 event、署名検証、2 段構成)
- ADR-004 §4 / §5 (SMS Webhook の署名検証、2 段構成)
- 一次ソース (Email): `../../acl/message/email.md` §2
- 一次ソース (SMS): `../../acl/message/sms.md` §2 (要 Plivo 書き換え) / ADR-004
- 受信仕様: `email-webhook-payload.md` / `sms-webhook-payload.md`
- 公開仕様: `normalized-events.md`
- 後段 UC: `../../use-cases/handle-provider-webhook.md`
- 用語区別: `../README.md` 「外部 ACL と内部 ACL の用語区別」節
