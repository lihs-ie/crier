# Slack チャネル ACL (Slack Web API)

メッセージ集約 (channel = Slack) を Slack Web API と連携させるための ACL。
Crier から Slack への送信 (chat.postMessage) と、Slack から Crier への Webhook 通知 (Events API + Interactivity) の双方向の境界を扱う。
本 ACL は API マッピングのみを記述する。プロバイダー選定根拠 / Workspace 構成 / OAuth インストールフロー / Suppression 連携 / 開発環境などの運用詳細は **Slack 専用 ADR (未起票)** で確定予定。

# 対応集約

- メッセージ (Message)
  - 該当 channel: Slack (Message 集約の `channel = Slack` のレコード)
- 呼び出し元 (Caller)
  - Slack Workspace 単位の Bot Token (`xoxb-`) と Signing Secret を保持する。Caller 別マルチ Workspace 構成として、各 Caller が自身の Slack App インストールに対応する Workspace 設定を持つ
- サプレッションリスト (SuppressionList)
  - Webhook の `app_uninstalled` / `tokens_revoked` を契機に SlackRecipient (および当該 Workspace 全体) を登録する副作用集約

# 利用する外部サービス

- Slack Web API (`https://slack.com/api`)

# エンドポイント情報

本 ACL は以下の 2 つのエンドポイントを扱う。

1. メッセージ送信 (Crier → Slack)
2. Webhook (Slack → Crier、Events API + Interactivity)

## 1. メッセージ送信 (chat.postMessage)

- Path: `/api/chat.postMessage`
- HTTP メソッド: `POST`
- Base URL: `https://slack.com`
- ドキュメント: https://api.slack.com/methods/chat.postMessage

### リクエストマッピング

- 対象ドメインモデル: Message (channel = Slack、Message 集約のフィールドを参照)
- リクエストボディ形式: JSON (`Content-Type: application/json`)

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| address.value | `channel` | 文字列 | 1 | Slack の channel ID または user ID。SlackRecipient の variant (PublicChannel `^C...$` / PrivateChannel `^G...$` / DirectMessage `^D...$` / User `^[UW]...$`) を問わず同じフィールドに設定する。Slack API 側は ID prefix から variant を識別する |
| content.text | `text` | 文字列 | 1 | SlackContent.text を本文として送る |
| sender.displayName | `username` | 文字列 | 0..1 | Bot username の上書き。Slack 側で as_user 設定が有効な場合のみ反映される |
| sender.iconURL | `icon_url` | 文字列 | 0..1 | Bot アイコン URL の上書き。HTTPS URL |
| sender.iconEmoji | `icon_emoji` | 文字列 | 0..1 | Bot アイコン絵文字の上書き。`:emoji_name:` 形式。`icon_url` と排他 (ドメイン側で SlackSender 不変条件として担保) |

### 不採用フィールド

| フィールド | 不採用理由 |
| - | - |
| `blocks` | Block Kit によるリッチメッセージ。Crier の `SlackContent` は `text` のみ保持するため未使用。Block Kit / Interactivity ボタンの対応は Slack 専用 ADR で別途検討 |
| `attachments` | legacy attachments。Slack 公式が `blocks` への移行を推奨 |
| `thread_ts` | スレッド返信。1 Message = 1 channel の独立投稿のため未使用 |
| `reply_broadcast` | スレッド返信を channel に broadcast するフラグ。`thread_ts` と組で使うため未使用 |
| `unfurl_links` / `unfurl_media` | URL / メディアの自動展開。Slack デフォルト動作に委譲し ACL では指定しない |
| `mrkdwn` | text 内の markdown 解釈フラグ (default: true)。Slack デフォルトに委譲 |
| `parse` | mention 解釈モード。Slack デフォルトに委譲 |
| `link_names` | mention link 化フラグ。Slack デフォルトに委譲 |
| `metadata` | カスタムメタデータ (Slack の event API でエコーされる仕組み)。MessageIdentifier の echo back 経路として将来検討候補 |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| Bot Token | ヘッダー (`Authorization: Bearer {BOT_TOKEN}`) | 必須 | 平文 | `xoxb-` で始まる Bot User OAuth Token。Caller 別マルチ Workspace 構成のため、Caller を解決して該当 Workspace の Bot Token を Secret Manager から取得する。Secret 名は Slack 専用 ADR で確定予定 |
| Content-Type | ヘッダー (`Content-Type: application/json`) | 必須 | 平文 | |

### レスポンスマッピング

- レスポンス形式: 成功時も HTTP `200 OK`。Slack はレスポンス JSON 内の `ok` フィールドで成否を返す (HTTP ステータスとは別)
- レスポンスボディ: JSON

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| (送信成否、`ok = true` で成功) | `ok` | 真偽値 | 1 | Slack API 全般の成否フラグ。`false` の場合は失敗扱い (`error` フィールドにエラーコード) |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | `ts` | 文字列 | 1 | Slack のメッセージ timestamp (例: `1234567890.123456`)。`ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `Slack`。Webhook の `block_actions` 時に `container.message_ts` として echo back される |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `Slack`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |

### エラー応答 (失敗時)

Slack はエラー時も多くの場合 HTTP 200 を返し、レスポンス JSON の `ok = false` および `error` フィールドで失敗を示す。

| `error` の値 | 区分 | DeliveryAttempt 反映 |
| - | - | - |
| `channel_not_found` / `not_in_channel` / `is_archived` / `user_not_found` | 永続失敗 | `permanentFailure` (errorCode は `error` の値) |
| `invalid_auth` / `not_authed` / `account_inactive` / `token_revoked` | 永続失敗 | `permanentFailure` (Bot Token 失効。Caller 設定確認後にリトライ。Webhook の `tokens_revoked` も同義) |
| `rate_limited` (HTTP 429 で `Retry-After` ヘッダー付き) | 一過性失敗 | `transientFailure` (`Retry-After` の値で `nextRetryAt` を補正) |
| `team_added_to_org` / `service_unavailable` 等 | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) |
| HTTP 500 / 502 / 503 / 504 / ネットワークタイムアウト | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) |
| 上記以外の `error` | 永続失敗 (デフォルト) | `permanentFailure` (errorCode は `error` の値) |

## 2. Webhook (Slack → Crier)

Slack からの受信は **Events API** (アプリイベント通知) と **Interactivity** (ユーザー操作通知) の 2 経路に分かれる。両者とも HMAC-SHA256 署名検証は同一仕様。

- Path: Crier 側で公開する Slack Webhook 受信エンドポイントの URL (Events API と Interactivity でそれぞれ Slack 管理画面に登録。URL 設計は Slack 専用 ADR で確定予定)
- HTTP メソッド: `POST` (Slack Platform から Crier への呼び出し方向)
- ドキュメント:
  - Events API: https://api.slack.com/apis/events-api
  - Interactivity: https://api.slack.com/interactivity/handling

### リクエストマッピング (Slack から受信する内容を Crier ドメインに射影)

- 対象ドメインモデル: Message (`MessageCommand` への変換)、SuppressionList (`AddSuppressionEntry` への変換)
- 受信スコープ: **`app_uninstalled` / `tokens_revoked` / `block_actions`** のみドメインに反映。それ以外 (`message` / `reaction_added` / `member_joined_channel` 等) は受信エンドポイント自体は受け取るが、ドメインへの反映は行わず ack のみで終了する

#### Events API (`app_uninstalled` / `tokens_revoked`)

- リクエストボディ形式: JSON

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| 受信 Bot の Caller 識別子 | `team_id` (Workspace ID) | 文字列 | 1 | Caller 別マルチ Workspace 構成のため、`team_id` から該当 Caller を解決する |
| イベント種別 | `event.type` | 文字列 | 1 | `app_uninstalled` / `tokens_revoked` のみ反映 |
| 発生時刻 (occurredAt) | `event_time` | 整数 | 1 | Unix epoch 秒。Crier 内では `日時` に変換 |

> 注: 初回 Webhook URL 登録時に Slack は `type=url_verification` リクエストを送る。本エンドポイントは `challenge` フィールドの値をそのまま HTTP 200 のボディに返す (この経路は Crier ドメインに反映しない)。

#### Interactivity (`block_actions`)

- リクエストボディ形式: `application/x-www-form-urlencoded`、`payload` キーに JSON 文字列が格納される

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| 受信 Bot の Caller 識別子 | `payload.team.id` (URL-decode した JSON 内) | 文字列 | 1 | `team_id` から Caller を解決 |
| イベント種別 | `payload.type` | 文字列 | 1 | `block_actions` のみ反映 |
| 発生時刻 (occurredAt) | `payload.actions[0].action_ts` | 文字列 (Unix epoch 秒、小数あり) | 1 | Crier 内では `日時` に変換 |
| (逆引き先) ProviderMessageIdentifier.value | `payload.container.message_ts` | 文字列 | 1 | chat.postMessage レスポンスの `ts` と一致。Message を逆引き |
| (補助) チャンネル | `payload.channel.id` | 文字列 | 1 | message_ts の文脈確認用 |

### イベント種別ごとの変換

| イベント種別 | 変換先 MessageCommand / 副作用 | 備考 |
| - | - | - |
| `app_uninstalled` (Events API) | (Message には直接コマンド発行はしない) + Caller の Workspace 設定を Suspended に遷移、`SuppressionList.AddSuppressionEntry(reason="app_uninstalled", source="automatic", occurredAt)` を当該 Workspace の全 Recipient 範囲で登録 (実装方針は Slack 専用 ADR で確定予定) | Slack には公式の Bounce イベントがないため、app_uninstalled を Bounce 相当として扱う |
| `tokens_revoked` (Events API) | (Message には直接コマンド発行はしない) + Caller の Bot Token を失効扱い、`SuppressionList.AddSuppressionEntry(reason="tokens_revoked", source="automatic", occurredAt)` を該当 user 範囲で登録 | Bot Token 失効後の送信はすべて永続失敗となるため抑止 |
| `block_actions` (Interactivity) | `MarkAsClicked(at = action_ts)` | `payload.container.message_ts` を `ProviderMessageIdentifier.value` として Message を逆引き。**注**: 現行ドメインの `SlackContent` は `text` のみサポートし、`block_actions` は Block Kit の interactive components (button / select / overflow / datepicker 等) を含むメッセージでしか発火しないため、現行構成下では実発火しない。Block Kit 対応は Slack 専用 ADR で別途検討 |
| 上記以外 (`message` / `reaction_added` / `member_joined_channel` / `member_left_channel` / `team_join` / 等) | (反映なし、ack のみ) | エンドポイントは受信し 200 を返すが、ドメインへの反映を行わない |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー (`X-Slack-Signature`) | 必須 | HMAC-SHA256 の hex 文字列 (`v0=` プレフィックス付き) | `v0:{X-Slack-Request-Timestamp}:{raw body}` を Workspace の Signing Secret で HMAC-SHA256 し、`v0={hex}` と比較する |
| タイムスタンプ | ヘッダー (`X-Slack-Request-Timestamp`) | 必須 | 整数 (Unix epoch 秒) | 再生攻撃防止のため、現在時刻との許容差 (Slack 公式推奨は 5 分) を超える場合は拒否 |

### レスポンスマッピング (Crier から Slack に返す内容)

- レスポンス形式: HTTP ステータス + 場合により JSON ボディ

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功 + Events API の `url_verification` チャレンジ | HTTP 200 OK + ボディに `challenge` の値 | Slack の URL 登録時の応答。Crier ドメインへの反映なし |
| 署名検証成功 + 通常イベント | HTTP 200 OK | 検証成功後、対象 Caller の Workspace 文脈で `app_uninstalled` / `tokens_revoked` / `block_actions` を抽出し、必要なら Pub/Sub に publish して非同期処理に委譲。それ以外のイベントは ack のみ |
| 署名検証失敗 | HTTP 401 Unauthorized | Slack Platform 側で再試行が走る場合がある |
| タイムスタンプ許容差超過 | HTTP 401 Unauthorized | 再生攻撃防止 |
| 重複イベント (Message 集約で `InvalidStateForCommand`) | HTTP 200 OK | Decider の `canTransitionTo` 判定で no-op 扱い |

# 変更履歴

- 著者: lihs
- 最終更新: 2026-05-08

## Open points (Slack 専用 ADR で確定予定)

- Slack Web API のプロバイダー採用根拠 (代替: Discord / Microsoft Teams / 自前 chat ops プラットフォーム)
- Caller 別マルチ Workspace の Bot Token / Signing Secret の Secret Manager 命名規則
- OAuth インストールフロー (Slack App の `/oauth_v2/authorize` → `/oauth_v2/access` の Caller 結合手順、State 管理)
- Webhook 受信時の Caller 解決方式 (`team_id` ベースの Workspace → Caller マップ)
- Block Kit (blocks / attachments) のサポート可否と SlackContent VO の拡張
- block_actions 発火に必要な interactive components (button / select / etc.) を SlackContent で扱う際の構造
- chat.postMessage の `metadata` フィールドを使った MessageIdentifier の echo back 経路 (Block Kit を使わずに block_actions 以外で逆引きする手段)
- 開発 / テスト環境 (専用 Slack Workspace の準備、Slack 公式の Manifest 機能の利用)
- Bot Token のローテーション運用 (Slack の token rotation 機能)
- Suppression List の Crier 集約 ↔ Slack 側 (app 再インストール時の解除整合) の同期戦略
- chat.postMessage 以外の補助 API (chat.update / chat.delete / conversations.list 等) の利用可否
