# WebhookIngestion BC

# コンテキスト

外部通知プロバイダ (SendGrid / Plivo 等) が発行する配信状態 Webhook を Crier の境界で受信し、署名検証 / 形式検証 / プロバイダ固有 payload からの正規化を行ったうえで、内部 Pub/Sub トピック (`email-webhook-events` / `sms-webhook-events`) に「内部正規化 events」として publish する Bounded Context。

本 BC は **集約を持たない** (translation only)。永続化された state も、`load` / `appends` で操作する EventStore も持たない。受信した外部プロバイダ payload を一過性の値オブジェクトとして parse し、即時に内部正規化 events に翻訳して publish する責務に限定される。配信状態の Message 集約への反映は Delivery BC の Message 集約 (`../delivery/message.md`) が担当し、`handle-provider-webhook` UC が本 BC の publish した events を Pub/Sub 経由で消費する。

本 BC が外部プロバイダの Webhook payload と直接接触する唯一の BC である。これは ADR-010 §10-4 における「外部 ACL」の責務に相当し、本 BC 以外の BC は外部 SaaS の payload を直接知らない。

# 含む集約

なし (translation only)。本 BC は集約・state・EventStore を持たない。

| 設計書ファイル | 役割 |
|---|---|
| `email-webhook-payload.md` | SendGrid Event Webhook の受信 payload 仕様 (本 BC スコープでの最小情報) |
| `sms-webhook-payload.md` | Plivo Status Callback Webhook の受信 payload 仕様 (本 BC スコープでの最小情報) |
| `normalized-events.md` | 本 BC が公開する内部正規化 events (Published Language) |
| `acl.md` | 外部プロバイダ payload → 内部正規化 events の翻訳ルール (外部 ACL) |

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| handle-provider-webhook | チャネル別 Webhook ハンドラ (`email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber`) | 内部正規化 events を購読し、Delivery BC の Message 集約に状態遷移コマンドを発行 | `../../use-cases/handle-provider-webhook.md` |

> 注: 上記 UC のうち、本 BC は「外部プロバイダ payload を受信して内部正規化 events に翻訳し publish する」前段 (受信 → 検証 → 正規化 → publish) を担う。Pub/Sub 経由で events を消費して Message 集約に反映する後段は、handle-provider-webhook UC のシーケンス図にある通り Delivery BC のモデル (`MessageEventStore` / `Message.decide`) と SuppressionAndOptOut BC のモデル (`SuppressionListEventStore` / `SuppressionList.decide`) を操作する。本 BC のモデルは関与しない。

# 対応サービス (ADR-013 §13-3、 1 UC = 1 Cloud Run binary)

cabal package `crier-webhook-ingestion` の executable stanza として 1 deployable binary を提供する (cabal target: `crier-webhook-ingestion:exe:<binary 名>`)。 本 BC は内部 Subscriber を持たない (handler-subscriber は UC 内の channel router に統合)。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-webhook-ingestion-uc-handle-provider-webhook` | ExternalProvider (SendGrid / Plivo / 将来 FCM / APNs / LINE / Slack) + 内部 Pub/Sub | 公開 HTTPS (POST /webhooks/{email\|sms\|push\|line\|slack}) + Pub/Sub `*-webhook-events` 購読 | 1 binary 内で channel router により受信 → 署名検証 (channel ごと SendGrid ECDSA / Plivo HMAC-SHA256 / 等) → 内部正規化 events 発行 (`EmailDelivered` / `EmailBounced` / `EmailSpamReported` 等) → 自 BC events 経由で Delivery BC `crier-delivery-sub-message-enqueue` 等 Subscriber が下流 Message 状態遷移を実施 | UC: `../../use-cases/handle-provider-webhook.md` |

> **Note**: 旧 ADR-009 §9-7 の 4 サービス (`email-webhook-receiver` / `sms-webhook-receiver` / `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber`) は ADR-013 §13-3 で 1 binary `crier-webhook-ingestion-uc-handle-provider-webhook` に統合。 channel ごとの署名検証 / route は同 binary 内 channel router で分岐し、 1 プロバイダの障害が他プロバイダに波及しないよう per-channel circuit breaker / async 分離で隔離する (実装フェーズで詳細設計)。 ingress = `all` (公開) は本 binary に限定され、 他全 BC binary は ingress = `internal` 固定 (ADR-013 §13-6 で ADR-009 §9-7 の方針継承)。

# 対応 Subscriber

`email-webhook-handler-subscriber` と `sms-webhook-handler-subscriber` の 2 種が本 BC に帰属する。これらは `subscribers/` 配下に独立した設計書を持たず、`handle-provider-webhook` UC のシーケンス図中の `ProviderWebhookHandler` として表現される (Email 経路 / SMS 経路の 2 つに分岐する)。

本 BC が発行する内部正規化 events は以下の subscriber が購読する。

- `email-webhook-handler-subscriber` (本 BC、Email 経路)
- `sms-webhook-handler-subscriber` (本 BC、SMS 経路)
- `audit-log-record-subscriber` (横断インフラ層、全 BC events を監査ログに記録)

# Published Language (本 BC が公開する内部正規化 events)

| Event | 発生条件 (外部プロバイダ payload の variant) | publish 先トピック | 主な購読側 |
|---|---|---|---|
| EmailDelivered | SendGrid event = `delivered` | `email-webhook-events` | email-webhook-handler-subscriber |
| EmailBounced | SendGrid event = `bounce` | `email-webhook-events` | email-webhook-handler-subscriber |
| EmailOpened | SendGrid event = `open` | `email-webhook-events` | email-webhook-handler-subscriber |
| EmailClicked | SendGrid event = `click` | `email-webhook-events` | email-webhook-handler-subscriber |
| EmailSpamReported | SendGrid event = `spamreport` | `email-webhook-events` | email-webhook-handler-subscriber |
| SmsDelivered | Plivo Status = `delivered` | `sms-webhook-events` | sms-webhook-handler-subscriber |
| SmsBounced | Plivo Status = `undelivered` または `failed` | `sms-webhook-events` | sms-webhook-handler-subscriber |

詳細は `normalized-events.md` を参照。

# 既存外部 ACL (`docs/fixed/internal/acl/`) との関係

`docs/fixed/internal/acl/message/{email,sms,line,push,slack}.md` は外部プロバイダ payload を Crier ドメインモデル (Message / SuppressionList 等) へ射影するための **チャネル別翻訳の一次ソース** として既に整備されている。本 BC の `acl.md` および `email-webhook-payload.md` / `sms-webhook-payload.md` は、これらを **本 BC のスコープ (受信 → 正規化 → publish の前段)** に絞って再構成したサブセットとして位置付ける。

| 既存ファイル | 本 BC のどの設計書が参照するか |
|---|---|
| `../../acl/message/email.md` §2 (Event Webhook) | `email-webhook-payload.md` / `acl.md` (Email 経路) |
| `../../acl/message/sms.md` §2 (Status Callback) | `sms-webhook-payload.md` / `acl.md` (SMS 経路) |
| `../../acl/message/line.md` (Webhook 部) | (本 BC の現スコープ外。LINE/Slack/Push 専用 ADR 起票時に本 BC へ受け入れる想定) |
| `../../acl/message/slack.md` (Webhook 部) | (同上) |
| `../../acl/message/push.md` | (Push は公式 Webhook を提供せず、Webhook 受信エンドポイント非設置。本 BC の対象外) |

> 注: `../../acl/message/sms.md` は既存記述上 Twilio 仕様で書かれているが、ADR-004 で SMS プロバイダーは **Plivo** に確定済み。本 BC の `sms-webhook-payload.md` および `acl.md` (SMS 経路) は ADR-004 を一次ソースとして Plivo 仕様で記述する。`../../acl/message/sms.md` の Plivo 仕様への書き換えは ADR-004 §備考「後続 ADR / 別作業で扱う項目」で別作業として残されている。

# 内部 ACL について (本 BC は内部 ACL を持たない)

本 BC は他 BC が公開する Published Language (`crier-{bc}-events`) を購読しない。よって `bounded-contexts/{bc}/acl.md` の慣例で扱われる「内部 ACL (BC ↔ BC 翻訳)」は本 BC には存在しない。

本 BC の `acl.md` は **外部 ACL (外部プロバイダ ↔ 内部システム翻訳)** を扱う。`bounded-contexts/README.md` の「外部 ACL と内部 ACL の用語区別」節で確定された分類のうち、外部 ACL 側に該当する。

| 用語 | 対象境界 | 翻訳の方向 | 本 BC での所在 |
|---|---|---|---|
| 外部 ACL | 外部プロバイダ ↔ 内部システム | プロバイダ payload → 内部正規化 events | `acl.md` (本 BC) / `../../acl/message/*.md` (一次ソース) |
| 内部 ACL | BC ↔ BC | 他 BC events → 自 BC モデル | (本 BC では該当なし) |

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

| 利用箇所 | Shared Kernel 型 | 一次ソース |
|---|---|---|
| EventIdentifier / ProviderMessageIdentifier の基底 | `Identifier` | `../_shared-kernel/identifier.md` |
| 受信時刻 / occurredAt フィールド | `Instant` | `../_shared-kernel/instant-and-timeline.md` |
| 正規化 events のチャネル種別 (Email / SMS) | `Channel` | `../_shared-kernel/channel.md` |
| payload 形式違反 / 署名検証失敗 / 未知 variant の表現 | `ValidationError` | `../_shared-kernel/validation-error.md` |

`I18nMap` / `Language` / `Timezone` (`../_shared-kernel/i18n.md`) は本 BC の関与する payload / events に登場しないため使用しない。`Timeline` (`../_shared-kernel/instant-and-timeline.md`) も本 BC は集約を持たないため使用しない (events の `occurredAt` は単一の `Instant` で表現)。

# 論理モデルとの関係

本 BC は集約を持たないため、`docs/fixed/internal/domains/` の論理モデル (集約定義) と直接対応する設計書は存在しない。Delivery BC の Message 集約 (`../../domains/message.md`) および SuppressionAndOptOut BC の SuppressionList 集約 (`../../domains/suppression-list.md`) が本 BC の publish した events を間接的に駆動する。

本 BC の `normalized-events.md` で定義する内部正規化 events は、`docs/fixed/internal/use-cases/handle-provider-webhook.md` の「Email チャネルの eventType 表」「SMS チャネルの eventType 表」と整合する。UC 設計書側の variant 表が本 BC の events 名と一致しない箇所がある場合は本 BC の `normalized-events.md` を一次ソースとし、UC 側の variant 表は本 BC の events への参照として更新する。

# 関連 ADR

- ADR-003: Email チャネル送信 (SendGrid Web API v3 + Event Webhook、§4 購読 event 5 種、§5 公開 Cloud Run + ECDSA 署名検証、§6 Webhook 処理 2 段構成)
- ADR-004: SMS チャネル送信 (Plivo Messaging API + Status Callback、§4 公開 Cloud Run + HMAC-SHA256 署名検証、§5 Webhook 処理 2 段構成)
- ADR-009 §9-7: WebhookIngestion BC のサービス棚卸し (4 サービス: `email-webhook-receiver` / `sms-webhook-receiver` / `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber`)
- ADR-009 (本 BC を 6 BC の一つとして識別、translation only として集約を持たないことを確定)
- ADR-010 §10-2 (BC ごとモデル独立、本 BC は集約を持たないため `crier-webhook-ingestion-domain` には translation 用の値オブジェクトのみが入る)
- ADR-010 §10-3 (Shared Kernel の範囲)
- ADR-010 §10-4 (Published Language + 受信 BC ACL ルール、本 BC のみ「外部 ACL」を扱う旨を踏襲)
- ADR-010 §10-5 (依存方向ルール、`crier-webhook-ingestion-events` は他 BC から import 可、`crier-webhook-ingestion-acl` は外部プロバイダ payload を取り扱う唯一の package)

# ファイル構成

```
webhook-ingestion/
├── README.md                    本ファイル
├── email-webhook-payload.md     SendGrid Event Webhook payload 仕様
├── sms-webhook-payload.md       Plivo Status Callback payload 仕様
├── normalized-events.md         内部正規化 events (Published Language)
└── acl.md                       外部プロバイダ payload → 内部正規化 events 翻訳 (外部 ACL)
```

本 BC は `domain.md` / `repositories.md` を持たない (translation only、集約・EventStore なしのため)。
