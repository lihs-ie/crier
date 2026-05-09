# Normalized Events (Published Language)

# コンテキスト

- WebhookIngestion BC が公開する内部正規化 events の仕様
- 外部プロバイダ (SendGrid / Plivo) の payload を本 BC の `acl.md` で翻訳した結果として publish される
- 後段の subscriber (`email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber` / `audit-log-record-subscriber`) が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる

本 BC は集約を持たないため、events は **集約状態の変化** を表すのではなく、**外部プロバイダの payload を内部 schema に正規化したシグナル** を表す。Message 集約の状態遷移は Delivery BC の Message 集約 (`../delivery/message.md`) が `MessageDelivered` / `MessageBounced` / `MessageRead` / `MessageClicked` 等の events を発行することで表現される (本 BC の events とは別物)。

# 正規化 events の variant 一覧

本 BC は 2 つのチャネル別 sum type を持つ。

## EmailWebhookEvent (publish 先トピック: `email-webhook-events`)

以下のいずれかを取る。

| variant | 発生条件 (SendGrid event) | 主な購読側 |
|---|---|---|
| EmailDelivered | `event = "delivered"` | email-webhook-handler-subscriber, audit-log-record-subscriber |
| EmailBounced | `event = "bounce"` (`type = "bounce"` または `type = "blocked"`) | email-webhook-handler-subscriber, audit-log-record-subscriber |
| EmailOpened | `event = "open"` | email-webhook-handler-subscriber, audit-log-record-subscriber |
| EmailClicked | `event = "click"` | email-webhook-handler-subscriber, audit-log-record-subscriber |
| EmailSpamReported | `event = "spamreport"` | email-webhook-handler-subscriber, audit-log-record-subscriber |

## SmsWebhookEvent (publish 先トピック: `sms-webhook-events`)

以下のいずれかを取る。

| variant | 発生条件 (Plivo Status) | 主な購読側 |
|---|---|---|
| SmsDelivered | `Status = "delivered"` | sms-webhook-handler-subscriber, audit-log-record-subscriber |
| SmsBounced | `Status = "undelivered"` または `Status = "failed"` | sms-webhook-handler-subscriber, audit-log-record-subscriber |

> SMS には Open / Click / SpamReport に相当するイベントが存在しない (`../../acl/message/sms.md` §2 / `../../use-cases/handle-provider-webhook.md` 参照)。よって SmsWebhookEvent には対応 variant を持たない。

# variant 別ペイロード

各 variant は共通エンベロープ (後述) に加えて、variant 固有の payload を持つ。

## EmailDelivered

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | SendGrid `event[].custom_args.messageIdentifier` から復元。送信時に必ず設定するため通常存在 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | SendGrid `event[].sg_message_id` から構成。`provider = SendGrid` 固定 |
| address | 宛先 | 文字列 | 1 | SendGrid `event[].email` |
| occurredAt | 発生時刻 | Instant | 1 | SendGrid `event[].timestamp` (Unix epoch 秒) を `Instant` に変換 |

## EmailBounced

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | EmailDelivered と同様 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | 同上 |
| address | 宛先 | 文字列 | 1 | 同上 |
| occurredAt | 発生時刻 | Instant | 1 | 同上 |
| bounceClassification | バウンス分類 | 文字列 | 0..1 | SendGrid `event[].type` (`bounce` または `blocked`) |
| reason | 失敗理由 | 文字列 | 0..1 | SendGrid `event[].reason` (SMTP code 等)。`SuppressionPolicy.classifyBounce` の入力として下流に伝搬 |

## EmailOpened

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | EmailDelivered と同様 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | 同上 |
| address | 宛先 | 文字列 | 1 | 同上 |
| occurredAt | 発生時刻 | Instant | 1 | 同上 |

## EmailClicked

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | EmailDelivered と同様 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | 同上 |
| address | 宛先 | 文字列 | 1 | 同上 |
| occurredAt | 発生時刻 | Instant | 1 | 同上 |
| clickedUrl | クリック先 URL | 文字列 | 0..1 | SendGrid `event[].url`。後段の Message 集約には現在反映しないが、監査ログ用に伝搬 |

## EmailSpamReported

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | EmailDelivered と同様 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | 同上 |
| callerIdentifier | 呼び出し元識別子 | CallerIdentifier | 1 | SuppressionList 鍵解決のために本 BC で `messageIdentifier` から `MessageEventStore.load` → `MessageDispatchEventStore.load` 経由で復元し payload に乗せる |
| source | 送信元 (email) | EmailAddress | 1 | SendGrid `event[].email` を `EmailAddress` として正規化。SuppressionList の対象 address |
| occurredAt | 発生時刻 | Instant | 1 | 同上 |

> 本 BC は `EmailSpamReported` event を発行する責務のみを持つ。本 event を購読し SuppressionList コマンドを発行する責務は SuppressionAndOptOut BC の `suppression-list-auto-update-subscriber` が担う (ADR-011 §11-1 ケース B、`../suppression-and-opt-out/acl.md` §WebhookIngestion BC events 翻訳節を参照)。本 BC の handler は本 event について SuppressionList コマンドを発行しない。

## SmsDelivered

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | StatusCallback URL のクエリパラメータ `messageIdentifier` から復元 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | Plivo `MessageUUID` から構成。`provider = Plivo` 固定 |
| address | 宛先 | 文字列 | 1 | Plivo `To` (E.164) |
| occurredAt | 発生時刻 | Instant | 1 | 受信時刻 (Plivo Status Callback 自体は payload に明示的な timestamp を持たないため、受信時刻で代用) |

## SmsBounced

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| messageIdentifier | メッセージ識別子 | MessageIdentifier | 0..1 | SmsDelivered と同様 |
| providerMessage | プロバイダメッセージ識別子 | ProviderMessageIdentifier | 1 | 同上 |
| address | 宛先 | 文字列 | 1 | 同上 |
| occurredAt | 発生時刻 | Instant | 1 | 同上 |
| failureKind | 失敗区分 | 文字列 | 1 | Plivo `Status` の値 (`undelivered` または `failed`) |
| errorCode | エラーコード | 文字列 | 0..1 | Plivo `ErrorCode`。`SuppressionPolicy.classifyBounce` の入力として下流に伝搬 (ADR-004 §8) |

# 共通エンベロープ

すべての正規化 event は以下の共通フィールドを持つ envelope に包んで Pub/Sub に publish する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー。本 BC で生成 |
| eventType | イベント種別 | 文字列 | 1 | `EmailDelivered` / `EmailBounced` / `EmailOpened` / `EmailClicked` / `EmailSpamReported` / `SmsDelivered` / `SmsBounced` のいずれか |
| channel | チャネル | Channel | 1 | `Email` (Email 系 variant 全て) または `SMS` (SMS 系 variant 全て)。`Shared Kernel` の `Channel` |
| occurredAt | 発生時刻 | Instant | 1 | variant 固有 payload の `occurredAt` と同値。エンベロープ側にも複製して保持 |
| receivedAt | 受信時刻 | Instant | 1 | `email-webhook-receiver` / `sms-webhook-receiver` が外部プロバイダから受信した時刻 |
| payload | ペイロード | (各 variant 固有) | 1 | 上記「variant 別ペイロード」 |

> 本 BC は集約を持たないため、Dispatch / Delivery 等の他 BC の events.md に存在する `aggregateIdentifier` / `aggregateType` / `sequenceNumber` は持たない。代わりに `channel` で配信先トピックを論理的に区別し、`receivedAt` で観測性を担保する。

# トピック分割と購読

| publish 先トピック | publish される variant | 主な購読 subscriber |
|---|---|---|
| `email-webhook-events` | EmailDelivered / EmailBounced / EmailOpened / EmailClicked / EmailSpamReported | email-webhook-handler-subscriber, audit-log-record-subscriber |
| `sms-webhook-events` | SmsDelivered / SmsBounced | sms-webhook-handler-subscriber, audit-log-record-subscriber |

トピックをチャネル別に分割する根拠:

- `handle-provider-webhook` UC でチャネル別 handler (`EmailWebhookHandler` / `SMSWebhookHandler`) が独立してスケールする (ADR-009 §9-7、ADR-010 §10-5)
- channel-mismatch 検査を subscriber 側で再度行う必要を減らす (`../../use-cases/handle-provider-webhook.md` §チャネル不一致)

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする。
- optional フィールド (例: `clickedUrl` / `errorCode` / `reason`) の追加・removal は非破壊。
- variant の追加 (例: 将来 LINE / Slack / Push の正規化 events を本 BC に取り込む場合) は非破壊。subscriber は未知 variant を `Unknown` として扱う設計を要求する (`../../use-cases/handle-provider-webhook.md` §未知 variant)。
- `eventType` の文字列値変更は破壊的変更。
- payload の意味変更 (例: `occurredAt` の単位変更) は破壊的変更。

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する (ADR-010 §後続項目)。

# 内部 ACL からの参照

本 BC events を購読する subscriber は以下の通り。

| subscriber | 翻訳先 / 操作 | 翻訳ルール所在 |
|---|---|---|
| email-webhook-handler-subscriber | EmailWebhookEvent (EmailDelivered / EmailBounced / EmailOpened / EmailClicked のみ) → Delivery BC の Message 集約コマンド (`MarkAsDelivered` / `MarkAsBounced` / `MarkAsRead` / `MarkAsClicked`)。EmailSpamReported は本 handler では扱わない | `../../use-cases/handle-provider-webhook.md` (Email 経路) / `../delivery/acl.md` §email-webhook-events |
| sms-webhook-handler-subscriber | SmsWebhookEvent → Delivery BC の Message 集約コマンド (`MarkAsDelivered` / `MarkAsBounced`) | `../../use-cases/handle-provider-webhook.md` (SMS 経路) |
| suppression-list-auto-update-subscriber (SuppressionAndOptOut BC 帰属) | EmailSpamReported → SuppressionAndOptOut BC の SuppressionList 集約コマンド (`AddSuppressionEntry`、reason=SpamReport, source=Automatic) | `../suppression-and-opt-out/acl.md` §WebhookIngestion BC events 翻訳節 (ADR-011 §11-1 ケース B) |
| audit-log-record-subscriber | 本 BC events を監査ログに記録 (variant 別の翻訳は行わない) | (なし、横断インフラ層) |

> ADR-011 §11-1 ケース B により、`EmailSpamReported` event を購読し SuppressionList コマンドを発行する責務は本 BC の handler ではなく SuppressionAndOptOut BC の `suppression-list-auto-update-subscriber` が担う。本 BC の `email-webhook-handler-subscriber` は Delivery BC の Message 集約コマンドのみを発行する。Delivery BC は `email-webhook-handler-subscriber` 経路で本 BC events を Message 状態遷移コマンドに翻訳する (依存方向は ADR-010 §10-5 に整合)。

# 関連

- ADR-009 §9-7: `email-webhook-receiver` / `sms-webhook-receiver` / `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber` の 4 サービス
- ADR-010 §10-4: Published Language + 受信 BC ACL ルール (本 BC の events.md に相当)
- 一次ソース (Email): `../../acl/message/email.md` §2 / ADR-003 §4
- 一次ソース (SMS): ADR-004 §4 / §5
- 翻訳ルール: `acl.md`
- 後段 UC: `../../use-cases/handle-provider-webhook.md`
