# Email Webhook Payload (SendGrid Event Webhook)

# コンテキスト

本ファイルは WebhookIngestion BC が `email-webhook-receiver` で受信する SendGrid Event Webhook の payload 仕様を、本 BC のスコープ (受信 → 署名検証 → 正規化 → publish の前段) に絞って記述する。

仕様の一次ソースは `../../acl/message/email.md` §2 (Event Webhook 受信節) および ADR-003 §4 / §5 / §6 とする。本ファイルは一次ソースをそのまま転記せず、本 BC の翻訳責務に必要な最小情報のみを抽出して記述する。

- 一次ソース: `../../acl/message/email.md` §2
- ADR: ADR-003 (Email チャネル送信、SendGrid 採用、ECDSA 署名検証)
- 公式ドキュメント: https://www.twilio.com/docs/sendgrid/for-developers/tracking-events/event

# エンドポイント

| 項目 | 値 |
|---|---|
| Path | `email-webhook-receiver` で公開される URL (運用時に SendGrid 管理画面に登録) |
| HTTP メソッド | POST (SendGrid → Crier 方向) |
| Content-Type | `application/json` |
| 公開度 | 公開 (Cloud Run ingress = `all`、ADR-003 §5 / ADR-009 §9-7 の例外) |
| 後続経路 | 署名検証成功後に Pub/Sub `email-webhook-events` トピックに publish |

# Payload 全体構造

SendGrid は 1 リクエストで複数イベントを JSON 配列として送信する。本 BC は配列要素 1 件を 1 つの内部正規化 event に翻訳して publish する。

| 階層 | 形態 | 備考 |
|---|---|---|
| トップレベル | 配列 | 配列要素 1 件 = 1 SendGrid event = 1 publish 単位 |
| 配列要素 | オブジェクト | 後述の「配列要素のフィールド」を参照 |

## 配列要素のフィールド (本 BC が参照する最小情報)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| `event` | イベント種別 | 文字列 | 1 | 本 BC が購読する variant: `delivered` / `bounce` / `spamreport` / `open` / `click`。それ以外は破棄 |
| `timestamp` | 発生時刻 | 整数 | 1 | Unix epoch 秒。Crier 内では `Instant` (`Shared Kernel`) に変換して `occurredAt` に詰める |
| `email` | 宛先 | 文字列 | 1 | Message.address.value との一致確認に使用 |
| `sg_message_id` | プロバイダメッセージ識別子 | 文字列 | 1 | `ProviderMessageIdentifier(provider=SendGrid, value=sg_message_id)` を構成。messageIdentifier 不在時の補助突合用 |
| `custom_args.messageIdentifier` | 内部メッセージ識別子 | 文字列 | 0..1 | 送信時に email-dispatcher が `Message.identifier.value` を埋め込む。echo back で受信。本 BC は MessageIdentifier として `Identifier.from` で復元する |
| `type` | バウンス分類 | 文字列 | 0..1 | `event = bounce` のときのみ。値は `bounce` または `blocked` |
| `reason` | 失敗理由 | 文字列 | 0..1 | `event = bounce` のときに設定されることが多い。SMTP code 等のプロバイダ固有文字列。後段の `SuppressionPolicy.classifyBounce` の入力として下流に伝搬 |
| `url` | クリック先 URL | 文字列 | 0..1 | `event = click` のときのみ |

> 本 BC は上記以外のフィールド (`smtp-id` / `sg_event_id` / `category` / `useragent` / `ip` 等) を参照しない。SendGrid は将来追加フィールドを送信する可能性があるが、本 BC は既知フィールドのみを抽出して publish し、未知フィールドは破棄する。

## 購読対象外 variant の扱い

`event` の値が `processed` / `deferred` / `dropped` / `group_unsubscribe` / `unsubscribe` などの場合、ADR-003 §4 で未購読とされている。本 BC は `email-webhook-receiver` でこれらを破棄し、Pub/Sub publish を行わない。

# 認証 / 署名検証

本 BC が受信する SendGrid Event Webhook は ECDSA 署名検証で改竄・なりすまし防止を行う (ADR-003 §5)。

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー `X-Twilio-Email-Event-Webhook-Signature` | 必須 | ECDSA 署名の Base64 文字列 | SendGrid 公開鍵 (Secret Manager `sendgrid-webhook-public-key`) で検証 |
| タイムスタンプ | ヘッダー `X-Twilio-Email-Event-Webhook-Timestamp` | 必須 | 整数 (Unix epoch) | 再生攻撃防止のため、受信時刻との許容差 (運用で定める閾値) を超える場合は拒否 |

検証の対象は **raw リクエストボディとタイムスタンプを結合した値**。本 BC は raw body を保持しつつ、検証成功後にのみ JSON parse を行う。

検証失敗・タイムスタンプ逸脱の場合は `ValidationError` (`Shared Kernel`) として表現し、`email-webhook-receiver` は HTTP 401 Unauthorized を返却する (Pub/Sub publish は行わない)。

# レスポンス (Crier → SendGrid)

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功・形式検証成功・publish 成功 | HTTP 200 OK (ボディなし) | 各配列要素を 1 つの publish 単位として正規化 events に翻訳済み |
| 署名検証失敗 | HTTP 401 Unauthorized | SendGrid 側で再試行が走る |
| タイムスタンプ逸脱 (再生攻撃疑い) | HTTP 401 Unauthorized | 同上 |
| 形式違反 (JSON parse 失敗 / 必須フィールド欠落) | HTTP 400 Bad Request | `ValidationError` として AuditLogger に記録、SendGrid 側で再試行されない設計 |

> `event` が購読対象外 variant、`messageIdentifier` 不在の単独受信、未知フィールド混入などは本 BC では破棄せず、後段の `email-webhook-handler-subscriber` (handle-provider-webhook UC) で破棄する。本 BC の `email-webhook-receiver` は publish 速度優先で薄く保つ方針 (ADR-003 §5)。

# 本 BC のスコープ境界

本 BC が本ファイルの payload に対して行う処理は以下に限定される。

1. raw body 保持 + ECDSA 署名検証
2. タイムスタンプ逸脱判定 (再生攻撃防止)
3. JSON parse (配列形式の検証)
4. 配列要素ごとに `event` を判定し、購読対象 variant のみを抽出
5. 抽出した variant を `acl.md` の翻訳ルールで内部正規化 events (`EmailDelivered` / `EmailBounced` / `EmailOpened` / `EmailClicked` / `EmailSpamReported`) に変換
6. Pub/Sub `email-webhook-events` トピックに publish

本 BC の責務外:

- Message 集約への状態遷移コマンド発行 (Delivery BC の責務、`handle-provider-webhook` UC が担当)
- HardBounce / SoftBounce の判定 (`SuppressionListUpdater` Subscriber の責務、SuppressionAndOptOut BC)
- SuppressionList への自動登録 (同上、ただし SpamReport は handle-provider-webhook UC が直接 SuppressionList に AddSuppressionEntry を発行)

# 関連

- 一次ソース: `../../acl/message/email.md` §2
- ADR-003: Email チャネル送信 (SendGrid 採用根拠、§4 購読 event 5 種、§5 ECDSA 署名検証、§6 Webhook 2 段構成)
- 後続 publish 仕様: `normalized-events.md` (Email 系正規化 events)
- 翻訳ルール: `acl.md` (SendGrid event variant → 内部 EmailWebhookEvent variant)
- 後段 UC: `../../use-cases/handle-provider-webhook.md` (Email 経路)
