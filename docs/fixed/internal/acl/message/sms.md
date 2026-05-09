# SMS チャネル ACL (Twilio Programmable Messaging)

メッセージ集約 (channel = SMS) を Twilio Programmable Messaging API と連携させるための ACL。
Crier から Twilio への送信 (Messages API) と、Twilio から Crier への配信ステータス通知 (Status Callback Webhook) の双方向の境界を扱う。
本 ACL は API マッピングのみを記述する。プロバイダー選定根拠 / Caller 別マルチ Account 構成詳細 / Subaccount 戦略 / 開発環境などの運用詳細は **SMS 専用 ADR (未起票)** で確定予定。

# 対応集約

- メッセージ (Message)
  - 該当 channel: SMS (Message 集約の `channel = SMS` のレコード)
- 呼び出し元 (Caller)
  - Twilio Account 単位の Account SID + Auth Token を保持する。Caller 別マルチ Account 構成として、各 Caller が自身の Twilio Account (または Subaccount) に対応する送信設定を持つ
- サプレッションリスト (SuppressionList)
  - 送信レスポンスおよび Status Callback Webhook の永続失敗 ErrorCode (Token 失効相当) を契機に SMSPhoneNumber を登録する副作用集約

# 利用する外部サービス

- Twilio Programmable Messaging API (`https://api.twilio.com/2010-04-01`)

# エンドポイント情報

本 ACL は以下の 2 つのエンドポイントを扱う。

1. メッセージ送信 (Crier → Twilio)
2. Status Callback (Twilio → Crier、配信ステータス Webhook)

Inbound SMS (ユーザーからの返信受信) は **本 ACL の対象外** とする。送信中心の用途のため、必要が生じた時点で別 ACL セクションまたは別ファイルとして起票する (Open points 参照)。

## 1. メッセージ送信 (Messages API)

- Path: `/2010-04-01/Accounts/{AccountSid}/Messages.json`
- HTTP メソッド: `POST`
- Base URL: `https://api.twilio.com`
- ドキュメント: https://www.twilio.com/docs/messaging/api/message-resource

> `{AccountSid}` は Caller 別マルチ Account 構成における該当 Twilio Account の SID。Caller 解決時に決定する。

### リクエストマッピング

- 対象ドメインモデル: Message (channel = SMS、Message 集約のフィールドを参照)
- リクエストボディ形式: `application/x-www-form-urlencoded` (Twilio API の標準)

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| sender.value | `From` | 文字列 | 1 | SMSSender の値 (英数字 / Long code (E.164) / Short code) をそのまま設定。MessagingServiceSid は採用しない (送信元指定をドメイン側で明示するため) |
| address.value | `To` | 文字列 | 1 | SMSPhoneNumber.value (E.164) |
| content.body | `Body` | 文字列 | 1 | SMS 本文。GSM-7 / UCS-2 のエンコード判定および segment 分割は Twilio 側で実施 |
| identifier.value | (Status Callback URL のクエリパラメータ等で伝達) | 文字列 | 1 | Twilio Messages API には SendGrid の `custom_args` 相当の echo back フィールドがないため、Status Callback URL に MessageIdentifier をクエリ埋込する経路を採用する想定 (Open points 参照) |

### 拡張フィールド (ドメインモデル外、設計上重要)

| フィールド | 用途 | 保持数 | 備考 |
| - | - | - | - |
| `StatusCallback` | 配信ステータス通知 URL | 1 | Crier 側で公開する `sms-webhook-receiver` の URL。Caller 別の URL またはクエリパラメータ埋込 (`?messageIdentifier={value}`) で MessageIdentifier を逆引き可能にする |

### 不採用フィールド

| フィールド | 不採用理由 |
| - | - |
| `MessagingServiceSid` | Twilio Messaging Service による送信元自動選択。ドメインの `SMSSender` を Crier 側で明示するため不採用。MessagingServiceSid 移行は SMS 専用 ADR で別途検討 |
| `MediaUrl` (MMS) | MMS 添付 (画像 / 動画)。`SMSContent` は `body` のみ保持するため未対応 |
| `ContentSid` / `ContentVariables` (Content API) | Twilio Content API のテンプレート機能。テンプレートは Crier の Template 集約で管理する方針のため不採用 |
| `MaxPrice` | 送信単価上限。Crier ドメインに対応概念がない |
| `ProvideFeedback` | 配信フィードバック取得フラグ。Status Callback で代替 |
| `ValidityPeriod` | キャリア側の有効期限。MVP 範囲外 |
| `SmartEncoded` / `ForceDelivery` | 文字エンコード自動最適化 / 強制配送。Twilio デフォルト動作に委譲 |
| `ScheduleType` / `SendAt` | Twilio 側スケジューリング。Crier の Scheduled state は Pub/Sub ack 遅延で実現するため不採用 (ADR-001 §8) |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| Account SID | URL パスの `{AccountSid}` 部分 | 必須 | 文字列 (`AC` で始まる 34 文字) | Caller 別マルチ Account 構成のため、Caller を解決して該当 Account の SID を取得 |
| Auth Token | ヘッダー (HTTP Basic Auth、`Authorization: Basic base64({AccountSid}:{AuthToken})`) | 必須 | 平文 | Auth Token は Secret Manager に保存。Cloud Run の Workload Identity 経由で参照 |
| Content-Type | ヘッダー (`Content-Type: application/x-www-form-urlencoded`) | 必須 | 平文 | |

### レスポンスマッピング

- レスポンス形式: 成功時は HTTP `201 Created`
- レスポンスボディ: JSON

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | `sid` (例: `SM` で始まる 34 文字) | 文字列 | 1 | `ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `Twilio`。Status Callback の `MessageSid` と一致 |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `Twilio`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |
| (送信受付時の状態、参考) | `status` | 文字列 | 1 | `queued` / `sending` のいずれか。Crier ドメインでは送信レスポンス受信時点を Sent と扱い、Twilio 内部キュー状態は反映しない |

### エラー応答 (失敗時) と SuppressionList 連携

Twilio はエラー時に HTTP 4xx / 5xx と JSON ボディ (`{"code": <int>, "message": "...", "more_info": "...", "status": <int>}`) を返す。

| `code` の代表例 | HTTP ステータス | 区分 | DeliveryAttempt 反映 | SuppressionList 反映 |
| - | - | - | - | - |
| `21211` (Invalid 'To' phone number) | 400 | 永続失敗 | `permanentFailure` (errorCode: `21211`) | HardBounce 相当として登録 |
| `21610` (Attempt to send to unsubscribed recipient) | 400 | 永続失敗 | `permanentFailure` (errorCode: `21610`) | HardBounce 相当として登録 |
| `21612` (The 'To' phone number is not currently reachable) | 400 | 永続失敗 | `permanentFailure` (errorCode: `21612`) | HardBounce 相当として登録 |
| `21408` (Permission to send an SMS has not been enabled for the region) | 400 | 永続失敗 | `permanentFailure` | 反映なし |
| `20003` (Authenticate) | 401 | 永続失敗 | `permanentFailure` (Caller の Auth Token 設定確認後にリトライ) | 反映なし |
| `20429` (Too Many Requests) | 429 | 一過性失敗 | `transientFailure` (`Retry-After` ヘッダーがあれば `nextRetryAt` 補正) | 反映なし |
| `20500` (Internal Server Error) | 500 | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) | 反映なし |
| ネットワークタイムアウト | - | 一過性失敗 | `transientFailure` | 反映なし |

> 注: Twilio エラーコードは数百種類あるため、HardBounce / SoftBounce 判定の完全マッピングは `SuppressionPolicy.classifyBounce` の運用ドキュメントで管理する。MVP は本表の代表例と「未知 errorCode は SoftBounce 扱い」 をデフォルトとする。

## 2. Status Callback (配信ステータス Webhook)

- Path: Crier 側で公開する `sms-webhook-receiver` の URL。Messages API の `StatusCallback` フィールドで指定する (Caller / MessageIdentifier をクエリパラメータで埋め込む想定)
- HTTP メソッド: `POST` (Twilio Platform から Crier への呼び出し方向)
- ドキュメント: https://www.twilio.com/docs/messaging/guides/track-outbound-message-status

### リクエストマッピング (Twilio から受信する内容を Crier ドメインに射影)

- 対象ドメインモデル: Message (`MessageCommand` への変換)、SuppressionList (`AddSuppressionEntry` への変換)
- リクエストボディ形式: `application/x-www-form-urlencoded`

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| (逆引き先) Message.identifier | URL クエリパラメータ `messageIdentifier` または `MessageSid` から逆引き | 文字列 | 1 | StatusCallback URL に埋め込んだクエリパラメータ、または `MessageSid` を `ProviderMessageIdentifier(provider=Twilio, value=MessageSid)` として Message を逆引き |
| (補助) ProviderMessageIdentifier.value | `MessageSid` | 文字列 | 1 | Messages API レスポンスの `sid` と一致 |
| (補助) Caller の Twilio Account | `AccountSid` | 文字列 | 1 | Caller 別マルチ Account 構成の文脈確認用 |
| ステータス | `MessageStatus` | 文字列 | 1 | `queued` / `sending` / `sent` / `delivered` / `undelivered` / `failed` のいずれか。Crier 側で `delivered` / `undelivered` / `failed` のみドメインに反映 |
| 失敗理由 | `ErrorCode` | 文字列 (整数値) | 0..1 | `undelivered` / `failed` のとき設定。`SuppressionPolicy.classifyBounce` の入力 |
| 失敗説明 | `ErrorMessage` | 文字列 | 0..1 | `ErrorCode` の人間可読説明。一部のみ提供 |
| 宛先 (検証用) | `To` | 文字列 | 1 | Message.address.value と一致確認に使用 |

### ステータス種別ごとの MessageCommand 変換

| `MessageStatus` | 変換先 MessageCommand / 副作用 | 備考 |
| - | - | - |
| `queued` / `sending` / `sent` | (反映なし、ack のみ) | Crier ドメインでは送信 API レスポンス受信時点で Sent と扱うため、本 Webhook 由来の `sent` は no-op (重複防止のため Decider の `canTransitionTo` で吸収) |
| `delivered` | `MarkAsDelivered(at = timestamp)` | Sent → Delivered |
| `undelivered` | `MarkAsBounced(at = timestamp)` | キャリア側で配送できなかったケース。`SuppressionPolicy.classifyBounce` で HardBounce / SoftBounce を判定し、HardBounce は SuppressionList に登録 |
| `failed` | `MarkAsBounced(at = timestamp)` | Twilio 内部での永続失敗。`ErrorCode` を `SuppressionPolicy.classifyBounce` に渡す |
| `read` (WhatsApp 等のリッチチャネル限定) | (反映なし、ack のみ) | SMS では通常届かない。本 ACL では SMS のみ対象のため無視 |

> 注: SMS には公式の Open / Click イベントが存在しない。`MessageRead` (既読) や `MessageClicked` (リンククリック) への遷移は SMS channel では発生しない。

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー (`X-Twilio-Signature`) | 必須 | HMAC-SHA1 の Base64 文字列 | `URL + foreach (key, value) sorted by key { key + value }` の文字列を該当 Caller の Auth Token で HMAC-SHA1 し Base64 エンコードした値を Crier 側で検証する。検証式の詳細は Twilio 公式ドキュメント参照 |

> 注: Twilio Webhook 検証は raw body ではなく **form params をソートして連結した値** で行うため、Crier 側では parsed form を保持しつつ検証可能。Email/SendGrid の ECDSA (raw body 必須) と異なる。

### レスポンスマッピング (Crier から Twilio に返す内容)

- レスポンス形式: HTTP ステータスのみ (ボディなし、または無視される)

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功 | HTTP 200 OK | 検証成功後、`MessageStatus` が `delivered` / `undelivered` / `failed` の場合のみ Pub/Sub `sms-webhook-events` トピックに publish して非同期処理に委譲。それ以外は ack のみ |
| 署名検証失敗 | HTTP 401 Unauthorized | Twilio Platform 側で再試行が走る |
| 重複イベント (Message 集約で `InvalidStateForCommand`) | HTTP 200 OK | Decider の `canTransitionTo` 判定で no-op 扱い |

# 変更履歴

- 著者: lihs
- 最終更新: 2026-05-08

## Open points (SMS 専用 ADR で確定予定)

- Twilio Programmable Messaging のプロバイダー採用根拠 (代替: AWS SNS / MessageBird / Vonage / Plivo / Bandwidth)
- Caller 別マルチ Account 構成における Account SID / Auth Token の Secret Manager 命名規則 (Subaccount 利用も含む)
- Auth Token のローテーション運用 (Twilio Console の Promote Secondary 機能)
- StatusCallback URL への MessageIdentifier 埋込方式 (クエリパラメータ vs パス vs `MessageSid` 逆引き)
- MessagingServiceSid への将来移行 (送信元プール化、A/B テスト機能、規制対応)
- 国別の送信規制 (US 10DLC / Toll-Free verification、UK / EU の Sender ID 規制、日本の文字数制限)
- Inbound SMS (ユーザーからの返信受信、STOP / HELP キーワード処理) への対応 — 別 ACL セクション or 別ファイルで起票
- MMS (画像 / 動画送信) への対応 — `SMSContent` への媒体フィールド拡張要否
- 開発 / テスト環境 (Twilio test credentials、`magic` 番号での擬似送信、Trial アカウント制約)
- `SuppressionPolicy.classifyBounce` の Twilio errorCode マッピング詳細 (HardBounce / SoftBounce 判定)
- 送信レート制限の Caller 別管理 (1 message/sec/long-code 等の Twilio 規制)
- Sandbox / Toll-free 番号と Long code / Short code の使い分けポリシー
