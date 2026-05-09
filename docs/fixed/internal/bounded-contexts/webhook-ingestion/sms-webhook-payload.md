# SMS Webhook Payload (Plivo Status Callback)

# コンテキスト

本ファイルは WebhookIngestion BC が `sms-webhook-receiver` で受信する Plivo Status Callback Webhook の payload 仕様を、本 BC のスコープ (受信 → 署名検証 → 正規化 → publish の前段) に絞って記述する。

仕様の一次ソースは ADR-004 §4 / §5 / §8 とする。`../../acl/message/sms.md` §2 は既存記述上 Twilio 仕様で書かれており、ADR-004 で SMS プロバイダーは **Plivo** に確定済み (ADR-004 §備考「後続 ADR / 別作業で扱う項目」で書き換え予定)。本 BC の設計書は ADR-004 を直接の一次ソースとし、Plivo 仕様で記述する。

- 一次ソース: ADR-004 §4 (公開 Cloud Run + HMAC-SHA256 署名検証)、§5 (Webhook 処理 2 段構成)、§8 (`SuppressionPolicy.classifyBounce` の Plivo errorCode マッピング MVP)
- 既存 ACL (要書き換え): `../../acl/message/sms.md` §2 (現状 Twilio 記述)
- ADR: ADR-004 (SMS チャネル送信、Plivo 採用、HMAC-SHA256 署名検証)
- 公式ドキュメント: https://www.plivo.com/docs/sms/concepts/sms-status-and-callback/

# エンドポイント

| 項目 | 値 |
|---|---|
| Path | `sms-webhook-receiver` で公開される URL (Messages API の Status Callback として Plivo 送信時に指定) |
| HTTP メソッド | POST (Plivo → Crier 方向) |
| Content-Type | `application/x-www-form-urlencoded` (Plivo の標準) |
| 公開度 | 公開 (Cloud Run ingress = `all`、ADR-004 §4 / ADR-009 §9-7 の例外) |
| 後続経路 | 署名検証成功後に Pub/Sub `sms-webhook-events` トピックに publish |

# Payload 全体構造

Plivo Status Callback は 1 リクエスト = 1 ステータス通知の form params で送信される (Email/SendGrid のような配列形式ではない)。本 BC は 1 リクエストを 1 つの内部正規化 event に翻訳して publish する。

## 受信フィールド (本 BC が参照する最小情報)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| `MessageUUID` | プロバイダメッセージ識別子 | 文字列 | 1 | Plivo Messages API レスポンスの `message_uuid` と一致。`ProviderMessageIdentifier(provider=Plivo, value=MessageUUID)` を構成 |
| `Status` | ステータス | 文字列 | 1 | 本 BC が購読する variant: `delivered` / `undelivered` / `failed`。中間ステータス (`queued` / `sending` / `sent`) は破棄 |
| `To` | 宛先 | 文字列 | 1 | E.164 形式。Message.address.value との一致確認に使用 |
| `From` | 送信元 | 文字列 | 1 | Long code (E.164 形式)。Caller の Plivo Account 配下に紐付く |
| `ErrorCode` | エラーコード | 文字列 (整数値) | 0..1 | `Status = undelivered` / `failed` のとき設定されることが多い。後段の `SuppressionPolicy.classifyBounce` の入力として下流に伝搬 |
| StatusCallback URL クエリパラメータ `messageIdentifier` | 内部メッセージ識別子 | 文字列 | 0..1 | Messages API 送信時に StatusCallback URL に埋め込んだ `Message.identifier.value` が echo back される。本 BC は MessageIdentifier として `Identifier.from` で復元する |

> Plivo は他にも `From` / `Units` / `TotalRate` / `TotalAmount` 等を送信するが、本 BC は上記以外のフィールドを参照しない。`AccountSID` 相当 (Plivo では `AuthID` または `AccountID` 表記) は Caller マルチ Account 構成における文脈確認用として将来取り込む可能性があるが、現スコープでは未参照。

## 購読対象外 Status の扱い

`Status` の値が `queued` / `sending` / `sent` などの中間ステータスの場合、ADR-004 §5 で「Crier ドメインでは送信 API レスポンス受信時点を Sent と扱うため重複防止のため反映しない」と確定されている。本 BC は `sms-webhook-receiver` でこれらを破棄し、Pub/Sub publish を行わない。

WhatsApp 等のリッチチャネル限定の `read` ステータスも SMS では到達しないため破棄対象。

# 認証 / 署名検証

本 BC が受信する Plivo Status Callback Webhook は HMAC-SHA256 署名検証で改竄・なりすまし防止を行う (ADR-004 §4)。

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー `X-Plivo-Signature-V3` | 必須 | HMAC-SHA256 の Base64 文字列 | 該当 Caller の Plivo Auth Token (Secret Manager `plivo-auth-token-{caller_identifier}`) を検証鍵として使用 |
| Nonce | ヘッダー `X-Plivo-Signature-V3-Nonce` | 必須 | 文字列 | 再生攻撃防止のための一意値。受信側で短期間の重複検出を行う (運用で定める閾値) |

検証の対象は Plivo 公式の署名計算式に従う (URL + Nonce + form params の連結に対する HMAC-SHA256)。詳細は Plivo 公式ドキュメント参照。

検証失敗・Nonce 重複の場合は `ValidationError` (`Shared Kernel`) として表現し、`sms-webhook-receiver` は HTTP 401 Unauthorized を返却する (Pub/Sub publish は行わない)。

# レスポンス (Crier → Plivo)

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功・購読対象 Status・publish 成功 | HTTP 200 OK (ボディなし) | 1 リクエスト = 1 publish 単位として正規化 events に翻訳済み |
| 署名検証成功・購読対象外 Status (中間ステータス) | HTTP 200 OK (ボディなし) | publish なし。Plivo に再試行させない |
| 署名検証失敗 | HTTP 401 Unauthorized | Plivo 側で再試行が走る |
| Nonce 重複 (再生攻撃疑い) | HTTP 401 Unauthorized | 同上 |
| 形式違反 (form parse 失敗 / 必須 form param 欠落) | HTTP 400 Bad Request | `ValidationError` として AuditLogger に記録 |

> `messageIdentifier` 不在 + `MessageUUID` のみ存在のケースの逆引き失敗は本 BC では破棄せず、後段の `sms-webhook-handler-subscriber` (handle-provider-webhook UC) で破棄する。本 BC の `sms-webhook-receiver` は publish 速度優先で薄く保つ方針 (ADR-004 §4)。

# 本 BC のスコープ境界

本 BC が本ファイルの payload に対して行う処理は以下に限定される。

1. raw form params 保持 + HMAC-SHA256 署名検証 + Nonce 重複検出
2. form parse + 必須フィールド検証
3. `Status` を判定し、購読対象 variant (`delivered` / `undelivered` / `failed`) のみを抽出
4. 抽出した variant を `acl.md` の翻訳ルールで内部正規化 events (`SmsDelivered` / `SmsBounced`) に変換
5. Pub/Sub `sms-webhook-events` トピックに publish

本 BC の責務外:

- Message 集約への状態遷移コマンド発行 (Delivery BC の責務、`handle-provider-webhook` UC が担当)
- HardBounce / SoftBounce の判定 (`SuppressionListUpdater` Subscriber の責務、SuppressionAndOptOut BC、ADR-004 §8 のマッピングを実装)
- SuppressionList への自動登録 (同上)
- Caller マルチ Account 構成における Auth Token の選択ロジック (本 BC は受信時点で URL クエリ等から Caller を識別済みの前提)

# Email Webhook との違い

| 観点 | Email (SendGrid) | SMS (Plivo) |
|---|---|---|
| Payload 形式 | JSON 配列 (1 リクエストに複数イベント) | form-encoded (1 リクエスト = 1 ステータス) |
| 署名アルゴリズム | ECDSA | HMAC-SHA256 |
| 検証鍵 | Crier 単一の SendGrid 公開鍵 | Caller 別 Plivo Auth Token (Caller マルチ Account 構成) |
| 検証対象 | raw body + Timestamp ヘッダ | URL + Nonce + form params の連結 |
| 内部メッセージ識別子の伝達経路 | `custom_args.messageIdentifier` (echo back) | StatusCallback URL のクエリパラメータ |
| 購読 variant 数 | 5 (`delivered` / `bounce` / `spamreport` / `open` / `click`) | 3 (`delivered` / `undelivered` / `failed`) |
| Open / Click 対応 | あり | なし (SMS には公式の Open / Click が存在しない) |
| SpamReport 対応 | あり (`spamreport`) | なし |

# 関連

- 一次ソース: ADR-004 §4 / §5 / §8
- 既存 ACL (要書き換え): `../../acl/message/sms.md` §2 (Twilio → Plivo)
- ADR-004: SMS チャネル送信 (Plivo 採用根拠、HMAC-SHA256 署名検証、Status Callback 2 段構成)
- ADR-009 §9-7: `sms-webhook-receiver` のサービス定義
- 後続 publish 仕様: `normalized-events.md` (SMS 系正規化 events)
- 翻訳ルール: `acl.md` (Plivo Status variant → 内部 SmsWebhookEvent variant)
- 後段 UC: `../../use-cases/handle-provider-webhook.md` (SMS 経路)
