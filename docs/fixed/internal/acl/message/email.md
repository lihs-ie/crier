# Email チャネル ACL (SendGrid)

メッセージ集約 (channel = Email) を Twilio SendGrid Web API v3 と連携させるための ACL。
Crier から SendGrid への送信 (Mail Send) と、SendGrid から Crier への配信イベント通知 (Event Webhook) の双方向の境界を扱う。
プロバイダー選定とパイプライン構成の根拠は ADR-003 を参照。

# 対応集約

- メッセージ (Message)
  - 該当 channel: Email (Message 集約の `channel = Email` のレコード)
- サプレッションリスト (SuppressionList)
  - Event Webhook の `bounce` (HardBounce 判定時) および `spamreport` を契機に登録される副作用集約

# 利用する外部サービス

- Twilio SendGrid

# エンドポイント情報

本 ACL は以下の 2 つのエンドポイントを扱う。

1. メール送信 (Crier → SendGrid)
2. Event Webhook (SendGrid → Crier)

## 1. メール送信 (Mail Send)

- Path: `/v3/mail/send`
- HTTP メソッド: `POST`
- ドキュメント: https://www.twilio.com/docs/sendgrid/api-reference/mail-send/mail-send

### リクエストマッピング

- 対象ドメインモデル: Message (channel = Email、Message 集約のフィールドを参照)

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| sender.emailAddress.value | `from.email` | 文字列 | 1 | From: ヘッダーの送信元アドレス |
| sender.displayName | `from.name` | 文字列 | 0..1 | From: ヘッダーの表示名 |
| sender.replyTo.value | `reply_to.email` | 文字列 | 0..1 | Reply-To: ヘッダー、未指定時は `from.email` |
| address.value | `personalizations[0].to[0].email` | 文字列 | 1 | 宛先メールアドレス。1 通 = 1 personalization に固定 |
| content.subject | `personalizations[0].subject` | 文字列 | 1 | 件名 |
| content.htmlBody | `content[type=text/html].value` | 文字列 | 0..1 | content 配列の `type=text/html` 要素 |
| content.plainBody | `content[type=text/plain].value` | 文字列 | 0..1 | content 配列の `type=text/plain` 要素 |
| content.preheader | `personalizations[0].headers["X-Preheader"]` | 文字列 | 0..1 | カスタムヘッダーとして付与 |
| identifier.value | `custom_args.messageIdentifier` | 文字列 | 1 | Event Webhook 側で `event[].messageIdentifier` として echo back され、Message 集約の逆引きキャリアーとなる |

### 拡張フィールド (ドメインモデル外、設計上重要)

ドメインモデルに対応するフィールドはないが、ADR-003 の方針上の必須要素として送信時に必ず設定する項目。

| フィールド | 用途 | 保持数 | 備考 |
| - | - | - | - |
| `mail_settings.sandbox_mode.enable` | Sandbox Mode 有効化 | 1 | staging 環境では `真` (実送信されず validation のみ)、production では `偽` |
| `custom_args.messageIdentifier` | Webhook で MessageIdentifier 逆引きするためのキャリアー | 1 | `identifier.value` をそのまま設定。Crier 内では Event Webhook 受信時のキー解決に使用 |

### 不採用フィールド (ADR-003 で送信に含めないと確定)

| フィールド | 不採用理由 |
| - | - |
| `template_id` / `personalizations[].dynamic_template_data` | テンプレートは Crier の Template 集約のみで管理 (ADR-003 §12)。SendGrid Dynamic Templates は使用しない |
| `attachments` | 現時点でドメインモデルに添付ファイルの概念がないため未対応 (ADR-003 後続項目) |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| API Key | ヘッダー (`Authorization: Bearer {API_KEY}`) | 必須 | 平文 | Secret Manager の `sendgrid-api-key` を Cloud Run の Workload Identity 経由で参照 |

### レスポンスマッピング

- レスポンス形式: 成功時は HTTP `202 Accepted`、ボディは空。プロバイダー追跡 ID は HTTP レスポンスヘッダー `X-Message-Id` で返却される

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | レスポンスヘッダー `X-Message-Id` | 文字列 | 1 | `ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `SendGrid` |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `SendGrid`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |

> 備考: SendGrid は `X-Message-Id` をメッセージ ID の prefix として返却する。Event Webhook で受信する `sg_message_id` はこの prefix を含む完全形 (例: `{X-Message-Id}.filter####-####-####`) のため、Webhook 側での突合は前方一致または `custom_args.messageIdentifier` 経由で行う。

### エラー応答 (失敗時)

| HTTP ステータス | 区分 | DeliveryAttempt 反映 |
| - | - | - |
| 400 / 401 / 403 / 413 | 永続失敗 | `permanentFailure` (errorCode はレスポンス JSON の `errors[0].field` または HTTP ステータス文字列) |
| 429 | 一過性失敗 (レート制限) | `transientFailure` (`Retry-After` ヘッダーの値で `nextRetryAt` を補正) |
| 500 / 502 / 503 / 504 / ネットワークタイムアウト | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) |

## 2. Event Webhook (配信イベント受信)

- Path: Crier 側で公開する `email-webhook-receiver` の URL (運用時に SendGrid 管理画面に登録)
- HTTP メソッド: `POST` (SendGrid から Crier への呼び出し方向)
- ドキュメント: https://www.twilio.com/docs/sendgrid/for-developers/tracking-events/event

> 注: 本エンドポイントは方向が逆 (受信側) の ACL。Crier 側が Server となり、SendGrid 側が Client となる。

### リクエストマッピング (SendGrid から受信する内容を Crier ドメインに射影)

- 対象ドメインモデル: Message (`MessageCommand` への変換)、SuppressionList (`AddSuppressionEntry` への変換)
- リクエストボディ形式: JSON 配列 (1 リクエストに複数イベントが含まれる)。以下は配列要素 1 件分のフィールド。

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| (逆引き先) Message.identifier | `event[].custom_args.messageIdentifier` | 文字列 | 1 | Mail Send 時に渡した `custom_args.messageIdentifier` がそのまま echo back される |
| (補助) ProviderMessageIdentifier.value | `event[].sg_message_id` | 文字列 | 1 | Mail Send レスポンスの `X-Message-Id` を prefix に持つ完全形。`messageIdentifier` 不在時の補助突合に使用 |
| イベント種別 | `event[].event` | 文字列 | 1 | `delivered` / `bounce` / `spamreport` / `open` / `click` のいずれかを購読。それ以外は破棄 |
| 発生時刻 (occurredAt) | `event[].timestamp` | 整数 | 1 | Unix epoch 秒。Crier 内では `日時` に変換 |
| 宛先 (検証用) | `event[].email` | 文字列 | 1 | Message.address.value と一致確認に使用 |
| バウンス分類 | `event[].type` | 文字列 | 0..1 | `bounce` の時のみ存在。値は `bounce` または `blocked` |
| バウンス理由 (SMTP code 等) | `event[].reason` | 文字列 | 0..1 | `bounce` の時のみ存在。`SuppressionPolicy.classifyBounce` の入力 |
| クリック先 URL | `event[].url` | 文字列 | 0..1 | `click` の時のみ存在 |

### イベント種別ごとの MessageCommand 変換

| `event[].event` | 変換先 MessageCommand | SuppressionList への副作用 | 備考 |
| - | - | - | - |
| `delivered` | `MarkAsDelivered(at = timestamp)` | なし | Sent → Delivered |
| `bounce` | `MarkAsBounced(at = timestamp)` | HardBounce 判定時のみ `AddSuppressionEntry(reason="hard_bounce")` | `SuppressionPolicy.classifyBounce` で HardBounce / SoftBounce を判定 |
| `spamreport` | (Message に直接コマンド発行はしない、終端化は handle-provider-webhook UC 側の判断) | `AddSuppressionEntry(reason="spam_report")` | ADR-003 §8 |
| `open` | `MarkAsRead(at = timestamp)` | なし | Delivered → Read |
| `click` | `MarkAsClicked(at = timestamp)` | なし | Delivered / Read → Clicked |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー (`X-Twilio-Email-Event-Webhook-Signature`) | 必須 | ECDSA 署名の Base64 文字列 | raw リクエストボディと `X-Twilio-Email-Event-Webhook-Timestamp` を結合した値に対する署名を、SendGrid 公開鍵 (Secret Manager の `sendgrid-webhook-public-key`) で検証 |
| タイムスタンプ | ヘッダー (`X-Twilio-Email-Event-Webhook-Timestamp`) | 必須 | 整数 (Unix epoch) | 再生攻撃防止のため、現在時刻との許容差 (運用で定める閾値) を超える場合は拒否 |

### レスポンスマッピング (Crier から SendGrid に返す内容)

- レスポンス形式: HTTP ステータスのみ (ボディなし)

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功 | HTTP 200 OK | 検証成功後、`email-webhook-receiver` は Pub/Sub `email-webhook-events` トピックに publish して即時 ack |
| 署名検証失敗 | HTTP 401 Unauthorized | SendGrid 側で再試行が走る (再試行後も失敗するペイロードは正規でないので無視される) |
| 重複イベント (Message 集約で `InvalidStateForCommand`) | HTTP 200 OK | Decider の `canTransitionTo` 判定で no-op 扱いとし、SendGrid 側の at-least-once 配信を吸収 |

# 変更履歴

- 著者: lihs
- 最終更新: 2026-05-08
