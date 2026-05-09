# Push 通知 ACL (FCM + APNs)

メッセージ集約 (channel = PushFCM および channel = PushAPNs) を Firebase Cloud Messaging (Android / Web 等) と Apple Push Notification service (iOS / macOS 等) に連携させるための ACL。
両 channel は異なる外部サービスを使うが、ドメインの `PushSender` / `PushContent` を共有するため、本 ACL は 1 ファイルで FCM 章と APNs 章を並置する。
本 ACL は API マッピングのみを記述する。プロバイダー選定根拠 / Caller 別マルチ App 構成詳細 / Push 通知ペイロード設計の運用詳細は **Push 専用 ADR (未起票)** で確定予定。

# 対応集約

- メッセージ (Message)
  - 該当 channel: PushFCM (Message 集約の `channel = PushFCM` のレコード) および PushAPNs (`channel = PushAPNs` のレコード)
- 呼び出し元 (Caller)
  - Caller 別マルチ App 構成として、各 Caller が自身の Firebase プロジェクトおよび APNs Auth Key 設定を保持する
- サプレッションリスト (SuppressionList)
  - 送信レスポンスの永続失敗 (Token 失効を示す errorCode) を契機に FCMRegistrationToken / APNsDeviceToken を登録する副作用集約

# 利用する外部サービス

| 外部サービス | 対応 channel | エンドポイント |
| - | - | - |
| Firebase Cloud Messaging (FCM) HTTP v1 API | PushFCM | `https://fcm.googleapis.com/v1/projects/{project_id}/messages:send` |
| Apple Push Notification service (APNs) | PushAPNs | `https://api.push.apple.com/3/device/{device_token}` (production) |

> 注: FCM Legacy HTTP API (`https://fcm.googleapis.com/fcm/send`、API Key 認証) は 2024 年 6 月で廃止済みのため使用しない。HTTP v1 API のみ採用する。

# エンドポイント情報

本 ACL は以下の 2 つの送信エンドポイントを扱う。Push は公式の配信ステータス Webhook を持たないため、受信エンドポイントは設置しない (詳細は本章末の「Webhook 受信エンドポイントの非設置」 節参照)。

1. FCM HTTP v1 メッセージ送信 (Crier → FCM)
2. APNs 通知送信 (Crier → APNs)

## 1. FCM HTTP v1 メッセージ送信 (channel = PushFCM)

- Path: `/v1/projects/{project_id}/messages:send`
- HTTP メソッド: `POST`
- Base URL: `https://fcm.googleapis.com`
- ドキュメント: https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages/send

> `{project_id}` は Caller 別マルチ App 構成における該当 Firebase プロジェクトの ID。Caller 解決時に決定する。

### リクエストマッピング

- 対象ドメインモデル: Message (channel = PushFCM、Message 集約のフィールドを参照)
- リクエストボディ形式: JSON (`Content-Type: application/json`)

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| address.value | `message.token` | 文字列 | 1 | FCMRegistrationToken の値部分 |
| content.title | `message.notification.title` | 文字列 | 1 | 1..100 文字 |
| content.body | `message.notification.body` | 文字列 | 1 | 1..500 文字 |
| content.imageURL | `message.notification.image` | 文字列 | 0..1 | HTTPS URL。リッチ通知用 |
| content.iconURL | `message.android.notification.icon` | 文字列 | 0..1 | HTTPS URL。Android 通知のアイコン上書き |
| content.clickAction | `message.android.notification.click_action` | 文字列 | 0..1 | タップ時に起動する Activity intent。Crier の `clickAction` は HTTPS URL 形式だが、FCM Android では Activity intent 文字列としても解釈される。ドメイン側の値の解釈方針は Push 専用 ADR で確定予定 |
| identifier.value | `message.data.messageIdentifier` | 文字列 | 1 | アプリ側で受信時に MessageIdentifier を逆引きできるようにする data field |

### 不採用フィールド

| フィールド | 不採用理由 |
| - | - |
| `message.topic` / `message.condition` | トピック購読送信。Crier の「1 Message = 1 Address」 原則と相違 |
| `message.notification.image` (APNs / WebPush 別系統設定) | 共通 `notification.image` のみ使用し、`apns.payload.aps.mutable-content` 等は不採用 (PushAPNs は別 channel で別途扱う) |
| `message.android.priority` | Crier ドメインに priority 概念がないため。MessageDispatch.priority は Pub/Sub topic ルーティング用で、FCM 個別通知の優先度とは別物 |
| `message.webpush` / `message.fcm_options.analytics_label` | Web Push / Analytics 連携は MVP 範囲外 |
| `validate_only` | デバッグ用フラグ。CI / staging では別途検討 |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| OAuth 2.0 Bearer Token | ヘッダー (`Authorization: Bearer {ACCESS_TOKEN}`) | 必須 | 平文 | Caller 別の Firebase Service Account JSON から発行された短期 access token (scope: `https://www.googleapis.com/auth/firebase.messaging`)。Service Account JSON は Secret Manager で管理し、Cloud Run の Workload Identity 経由で参照後、自前の token middleware が短期 access token を取得する |
| Content-Type | ヘッダー (`Content-Type: application/json`) | 必須 | 平文 | |

### レスポンスマッピング

- レスポンス形式: 成功時は HTTP `200 OK`
- レスポンスボディ: JSON

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | `name` (例: `projects/{project_id}/messages/{message_id}`) | 文字列 | 1 | `ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `FCM`。フォーマットの末尾セグメント (`{message_id}`) のみを抜き出して保存するか、`name` 全体を保存するかは実装方針として Push 専用 ADR で確定予定 |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `FCM`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |

### エラー応答 (失敗時) と SuppressionList 連携

FCM はエラー時に HTTP 4xx / 5xx と JSON ボディ (`{"error": {"code": ..., "status": "...", "details": [...]}}`) を返す。

| `error.status` | 区分 | DeliveryAttempt 反映 | SuppressionList 反映 |
| - | - | - | - |
| `UNREGISTERED` | 永続失敗 (Token 失効) | `permanentFailure` (errorCode: `UNREGISTERED`) | HardBounce 相当として `AddSuppressionEntry(message.address, reason="hard_bounce", source="automatic")` |
| `INVALID_ARGUMENT` (token 形式不正) | 永続失敗 | `permanentFailure` (errorCode: `INVALID_ARGUMENT`) | HardBounce 相当として登録 |
| `SENDER_ID_MISMATCH` (Token が別 Firebase プロジェクト発行) | 永続失敗 | `permanentFailure` (errorCode: `SENDER_ID_MISMATCH`) | HardBounce 相当として登録 |
| `PERMISSION_DENIED` / `UNAUTHENTICATED` | 永続失敗 | `permanentFailure` (Caller の Service Account 設定確認後にリトライ) | 反映なし |
| `QUOTA_EXCEEDED` (HTTP 429) | 一過性失敗 | `transientFailure` (`Retry-After` ヘッダーがあれば `nextRetryAt` 補正) | 反映なし |
| `UNAVAILABLE` / `INTERNAL` (HTTP 503 / 500) | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) | 反映なし |
| ネットワークタイムアウト | 一過性失敗 | `transientFailure` | 反映なし |

## 2. APNs 通知送信 (channel = PushAPNs)

- Path: `/3/device/{device_token}`
- HTTP メソッド: `POST` (HTTP/2 必須)
- Base URL: `https://api.push.apple.com` (production)、`https://api.sandbox.push.apple.com` (development / staging)
- ドキュメント: https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns

> `{device_token}` は APNsDeviceToken の値部分 (64 文字小文字 16 進数)。

### リクエストマッピング

- 対象ドメインモデル: Message (channel = PushAPNs、Message 集約のフィールドを参照)
- リクエストボディ形式: JSON (`Content-Type: application/json`)

| ドメインモデルのフィールド | リクエストボディ / ヘッダー | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| address.value | URL パスの `{device_token}` | 文字列 | 1 | APNsDeviceToken.value (64 文字小文字 16 進数) |
| content.title | `aps.alert.title` (ボディ) | 文字列 | 1 | 1..100 文字 |
| content.body | `aps.alert.body` (ボディ) | 文字列 | 1 | 1..500 文字 |
| content.imageURL | `imageURL` (ボディ root、カスタムフィールド) | 文字列 | 0..1 | APNs 自体は image を直接表示しない。アプリ側の Notification Service Extension が `mutable-content=1` 時に取得して添付する想定。アプリ側実装方針は Push 専用 ADR で確定予定 |
| content.iconURL | `iconURL` (ボディ root、カスタムフィールド) | 文字列 | 0..1 | APNs 標準にアイコン上書きフィールドはないため、アプリ側でカスタム描画する場合に使用 |
| content.clickAction | `clickAction` (ボディ root、カスタムフィールド) | 文字列 | 0..1 | タップ時の deep link URL。アプリ側でハンドリング |
| identifier.value | `messageIdentifier` (ボディ root、カスタムフィールド) | 文字列 | 1 | アプリ側で受信時に MessageIdentifier を逆引きできるようにする |

### 必須ヘッダー (ドメインモデル外、設計上必須)

| ヘッダー名 | 値 | 必須 | 備考 |
| - | - | - | - |
| `apns-topic` | bundle ID (例: `com.example.app`) | 必須 | Caller 別マルチ App 構成における該当アプリの bundle ID。Caller 解決時に決定 |
| `apns-push-type` | `alert` | 必須 | 可視通知のため `alert` 固定。background / voip / mdm 等は対象外 (Push 専用 ADR で別途検討) |
| `apns-priority` | `10` | 必須 | immediate priority。Crier ドメインに priority 概念がないため固定値 |
| `apns-expiration` | `0` (未指定の動作) または計算した Unix epoch | 任意 | 既定では 0 (即時失効、APNs 内蔵 retry のみ)。長期保持は Push 専用 ADR で検討 |
| `apns-id` | UUID (省略時は APNs が生成) | 任意 | 任意で生成しても良いが、レスポンスヘッダ `apns-id` で必ず返るためそちらを採用する |

### 不採用フィールド

| フィールド | 不採用理由 |
| - | - |
| `aps.badge` | アプリのバッジ数。Crier ドメインに badge 概念がない |
| `aps.sound` | デフォルトサウンドを APNs に委譲、明示指定しない |
| `aps.thread-id` / `aps.category` | スレッド化・通知カテゴリ。Crier ドメインに対応概念がない |
| `aps.content-available` (silent push) | 可視通知のみ対象 (`apns-push-type=alert`) |
| `aps.mutable-content` | Notification Service Extension の起動フラグ。imageURL を扱う場合は将来 ADR で有効化を検討 |
| `apns-collapse-id` | 通知の集約。Crier ドメインに対応概念がない |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| Bearer Token (Provider Token) | ヘッダー (`Authorization: bearer {JWT}`) | 必須 | ES256 で署名された JWT | Apple Developer Console で発行した APNs Auth Key (`.p8`)、Key ID、Team ID、有効期限 (1 時間以内) で JWT を生成する。`.p8` ファイルは Caller 別マルチ App 構成のため Caller 単位で Secret Manager に格納し、Cloud Run の Workload Identity 経由で参照する |
| Content-Type | ヘッダー (`Content-Type: application/json`) | 必須 | 平文 | |

> 注: 旧来の Certificate-based 認証 (TLS client cert `.p12`) は採用しない。Token-based JWT のみを使う。

### レスポンスマッピング

- レスポンス形式: 成功時は HTTP `200 OK`、ボディは空。プロバイダー追跡 ID は HTTP レスポンスヘッダー `apns-id` で返却される

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | レスポンスヘッダー `apns-id` | 文字列 | 1 | UUID 形式。`ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `APNs` |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `APNs`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |

### エラー応答 (失敗時) と SuppressionList 連携

APNs はエラー時に HTTP 4xx / 5xx とレスポンスボディ JSON (`{"reason": "...", "timestamp": ...}`) を返す。

| `reason` の値 | HTTP ステータス | 区分 | DeliveryAttempt 反映 | SuppressionList 反映 |
| - | - | - | - | - |
| `BadDeviceToken` | 400 | 永続失敗 (Token 不正) | `permanentFailure` (errorCode: `BadDeviceToken`) | HardBounce 相当として `AddSuppressionEntry(message.address, reason="hard_bounce", source="automatic")` |
| `Unregistered` | 410 | 永続失敗 (Token 失効) | `permanentFailure` (errorCode: `Unregistered`) | HardBounce 相当として登録 |
| `DeviceTokenNotForTopic` | 400 | 永続失敗 (bundle ID と Token 不一致) | `permanentFailure` (errorCode: `DeviceTokenNotForTopic`) | HardBounce 相当として登録 |
| `BadCertificate` / `BadCertificateEnvironment` / `Forbidden` | 403 | 永続失敗 (認証問題) | `permanentFailure` (Caller の `.p8` / Team ID / bundle ID 設定確認後にリトライ) | 反映なし |
| `ExpiredProviderToken` | 403 | 一過性失敗 (JWT 期限切れ) | `transientFailure` (即時 JWT 再発行後にリトライ) | 反映なし |
| `TooManyRequests` | 429 | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) | 反映なし |
| `InternalServerError` / `ServiceUnavailable` | 500 / 503 | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) | 反映なし |
| ネットワークタイムアウト / HTTP/2 ストリームエラー | - | 一過性失敗 | `transientFailure` | 反映なし |

## Webhook 受信エンドポイントの非設置

FCM および APNs は **公式の Delivered / Bounce / Open / Click 系の配信ステータス Webhook を提供していない**。配送結果の判定は本 ACL の以下に集約される。

| ドメインの状態遷移 | Push における判定経路 |
| - | - |
| Sent | 送信 API レスポンスが成功 (FCM: HTTP 200 + `name` / APNs: HTTP 200 + `apns-id`) |
| Bounced | 送信 API レスポンスのエラーコード (FCM: `UNREGISTERED` / `INVALID_ARGUMENT` / `SENDER_ID_MISMATCH`、APNs: `BadDeviceToken` / `Unregistered` / `DeviceTokenNotForTopic`) → `SuppressionListUpdater` が SuppressionList に登録 |
| Delivered / Read / Clicked | **取得不可**。これらの状態遷移は Push channel では発生しない (ドメインモデルの状態機械上は到達しないだけで、不変条件違反ではない) |

このため、本 ACL では Webhook 受信エンドポイント (Slack の Events API / LINE の Webhook URL に相当するもの) を設置しない。

# 変更履歴

- 著者: lihs
- 最終更新: 2026-05-08

## Open points (Push 専用 ADR で確定予定)

- FCM HTTP v1 API および APNs Token-based 認証の採用根拠 (代替: OneSignal / Pusher Beams 等の SaaS 経由)
- Caller 別マルチ App 構成での Firebase Service Account JSON および APNs Auth Key (`.p8` + Key ID + Team ID + Bundle ID) の Secret Manager 命名規則
- APNs JWT の発行サイクル (再利用上限は 60 分。Caller 別の有効 JWT を Cloud Run 内でキャッシュする実装方針)
- FCM Service Account JSON から OAuth access token を取得する経路 (自前 middleware vs google-oauth2-haskell 等のライブラリ)
- `content.imageURL` の APNs 側ハンドリング (Notification Service Extension 利用、`mutable-content=1` の有無)
- `content.clickAction` の意味解釈 (FCM Android Activity intent / APNs カスタムフィールド deep link / 共通的な解釈)
- 開発 / テスト環境 (FCM の `validate_only=true` と APNs sandbox 環境 `api.sandbox.push.apple.com` の併用方針)
- 失効 Token の SuppressionList 登録ポリシー (即時登録 vs N 回連続失敗で登録)
- Web Push / macOS / watchOS 等の他 Push バリアントの取扱い (現行は Android = FCM、iOS = APNs に限定)
- アプリ側 SDK でのカスタム webhook back to Crier (Click / Open のアプリ起源イベント) の対応可否
