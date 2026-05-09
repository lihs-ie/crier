# LINE チャネル ACL (LINE Messaging API)

メッセージ集約 (channel = LINE) を LINE Messaging API と連携させるための ACL。
Crier から LINE への送信 (Push Message) と、LINE から Crier への Webhook 通知 (unfollow / postback) の双方向の境界を扱う。
本 ACL は API マッピングのみを記述する。プロバイダー選定根拠 / Bot 構成 / Suppression 連携 / 開発環境などの運用詳細は **LINE 専用 ADR (未起票)** で確定予定。

# 対応集約

- メッセージ (Message)
  - 該当 channel: LINE (Message 集約の `channel = LINE` のレコード)
- 呼び出し元 (Caller)
  - LINE Bot 単位の Channel Access Token / Channel Secret を保持する。Caller 別マルチ Bot 構成として、各 Caller が自身の LINE Channel に対応する Bot 設定を持つ
- サプレッションリスト (SuppressionList)
  - Webhook の `unfollow` を契機に LineRecipient を登録する副作用集約

# 利用する外部サービス

- LINE Messaging API (`https://api.line.me/v2/bot`)

# エンドポイント情報

本 ACL は以下の 2 つのエンドポイントを扱う。

1. メッセージ送信 (Crier → LINE)
2. Webhook (LINE → Crier)

## 1. メッセージ送信 (Push Message)

- Path: `/v2/bot/message/push`
- HTTP メソッド: `POST`
- Base URL: `https://api.line.me`
- ドキュメント: https://developers.line.biz/en/reference/messaging-api/#send-push-message

### リクエストマッピング

- 対象ドメインモデル: Message (channel = LINE、Message 集約のフィールドを参照)
- リクエストボディ形式: JSON

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| address.value | `to` | 文字列 | 1 | LINE 識別子の値部分。LineRecipient の variant (User / Group / Room) を問わず同じフィールドに設定する。LINE API 側は ID prefix (`U` / `C` / `R`) で variant を識別する |
| content.text | `messages[0].text` | 文字列 | 1 | LineContent.text を 1 つのテキストメッセージとして送る |
| (固定値) | `messages[0].type` | 文字列 | 1 | 固定値 `text`。Crier ドメインでは text メッセージのみサポート (sticker / image / video / template / flex は LINE 専用 ADR で取り扱い検討) |
| identifier.value | `messages[0].quickReply` 不使用 / 拡張ヘッダ等で MessageIdentifier を伝達する経路は別途検討 | (文字列) | (0..1) | LINE Push API には custom_args 相当のフィールドがないため、現行は LineRecipient + Webhook 時刻による近似突合となる。ProviderMessageIdentifier 経由の正確な突合は X-Line-Request-Id (レスポンス) 参照 |

### 不採用フィールド

| フィールド | 不採用理由 |
| - | - |
| `messages[*].type` で `sticker` / `image` / `video` / `audio` / `location` / `imagemap` / `template` / `flex` 等 | Crier の `LineContent` は `text` のみ保持するため。リッチメッセージ対応は LINE 専用 ADR で別途検討 |
| `messages[*].quickReply` | Quick Reply はユーザー操作の選択肢を埋め込む拡張機能。現行ドメインに対応概念がない |
| `notificationDisabled` (true 指定でプッシュ通知抑制) | 通知抑止は LINE クライアント側機能で、Crier ドメインでは未対応 |
| `customAggregationUnits` | LINE 集計タグ。本 ACL の対象外 |

### sender.displayName の扱い

`LineSender.displayName` は LINE Push API のリクエストには反映されない。LINE Bot の表示名は LINE Developers Console (Caller 別 Bot 設定) で固定される。Crier ドメインの `sender.displayName` は audit log および将来の表示用として保持するのみ。

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| Channel Access Token | ヘッダー (`Authorization: Bearer {CHANNEL_ACCESS_TOKEN}`) | 必須 | 平文 | Caller 別マルチ Bot 構成のため、Caller を解決して該当 Bot の Channel Access Token を Secret Manager から取得する。Secret 名は LINE 専用 ADR で確定予定 |
| Content-Type | ヘッダー (`Content-Type: application/json`) | 必須 | 平文 | |

### レスポンスマッピング

- レスポンス形式: 成功時は HTTP `200 OK`、ボディは空 JSON (`{}`)。リクエスト追跡 ID は HTTP レスポンスヘッダー `X-Line-Request-Id` で返却される

| 集約のフィールド | レスポンス | レスポンス上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.value | レスポンスヘッダー `X-Line-Request-Id` | 文字列 | 1 | `ProviderMessageIdentifier` の `value` に設定。`provider` は固定で `LineMessagingAPI` |
| DeliveryAttempt.outcome (SuccessOutcome).providerMessage.provider | (固定値 `LineMessagingAPI`) | 文字列 | 1 | レスポンス由来でなく送信先プロバイダーから決定 |

### エラー応答 (失敗時)

| HTTP ステータス | 区分 | DeliveryAttempt 反映 |
| - | - | - |
| 400 (`Invalid request body` 等) | 永続失敗 | `permanentFailure` (errorCode はレスポンス JSON の `message`) |
| 401 (`The channel access token has expired` 等) | 永続失敗 | `permanentFailure` (Channel Access Token 失効。Caller 設定確認後にリトライ) |
| 403 (`Not authorized` 等) | 永続失敗 | `permanentFailure` (Bot がブロックされている / アクセス権限不足) |
| 429 (`Too many requests`) | 一過性失敗 | `transientFailure` (`Retry-After` ヘッダーがあれば `nextRetryAt` を補正) |
| 500 / 502 / 503 / 504 / ネットワークタイムアウト | 一過性失敗 | `transientFailure` (`RetryPolicy.nextRetryAt` で算出) |

## 2. Webhook (LINE → Crier)

- Path: Crier 側で公開する LINE Webhook 受信エンドポイントの URL (Caller 別 Bot ごとに LINE Developers Console に登録。URL 設計は LINE 専用 ADR で確定予定)
- HTTP メソッド: `POST` (LINE Platform から Crier への呼び出し方向)
- ドキュメント: https://developers.line.biz/en/reference/messaging-api/#webhooks

### リクエストマッピング (LINE から受信する内容を Crier ドメインに射影)

- 対象ドメインモデル: Message (`MessageCommand` への変換)、SuppressionList (`AddSuppressionEntry` への変換)
- リクエストボディ形式: JSON。1 リクエストに複数イベントが `events` 配列に含まれる
- 受信スコープ: **`unfollow` と `postback` のみ** ドメインに反映。`follow` / `message` / `videoPlayComplete` / `memberJoined` / `memberLeft` / `accountLink` 等は受信エンドポイント自体は受け取るが、ドメインへの反映は行わず ack のみで終了する

| ドメインモデルのフィールド | リクエストボディ | リクエスト上の型 | 保持数 | 備考 |
| - | - | - | - | - |
| 受信 Bot の Caller 識別子 | (URL パスまたは X-Line-Signature 検証時に Channel Secret から解決) | 文字列 | 1 | Caller 別マルチ Bot 構成のため、Webhook ごとに Caller を解決する必要がある。解決方式 (URL パス埋込 / Channel Secret マップ) は LINE 専用 ADR で確定予定 |
| イベント種別 | `events[].type` | 文字列 | 1 | `unfollow` / `postback` のみ反映。それ以外は破棄 |
| 発生時刻 (occurredAt) | `events[].timestamp` | 整数 | 1 | Unix epoch ミリ秒。Crier 内では `日時` に変換 |
| LineRecipient | `events[].source.userId` / `events[].source.groupId` / `events[].source.roomId` | 文字列 | 1 | `source.type` (`user` / `group` / `room`) で variant を識別 |
| (postback 時) postback データ | `events[].postback.data` | 文字列 | 0..1 | postback アクション送信時に埋め込んだ data。Crier では将来 MessageIdentifier をここに埋め込む経路を検討予定 (LINE 専用 ADR) |

### イベント種別ごとの変換

| `events[].type` | 変換先 MessageCommand / 副作用 | 備考 |
| - | - | - |
| `unfollow` | (Message に直接コマンド発行はしない) + `SuppressionList.AddSuppressionEntry(message.address = LineRecipient, reason="unfollow", source="automatic", occurredAt)` | LINE には公式の Bounce イベントがないため、unfollow を SuppressionList 登録の契機とする |
| `postback` | `MarkAsClicked(at = timestamp)` | Delivered / Read 経由を通らず Clicked へ直接遷移する。**注**: 現行ドメインの `LineContent` は `text` のみサポートし、postback アクションは text 単体メッセージでは発火しない。実装上は LINE 専用 ADR で text 以外のメッセージタイプ (Quick Reply / Flex 等) サポート判断と併せて確定する |
| 上記以外 (`follow` / `message` / `videoPlayComplete` / 等) | (反映なし、ack のみ) | エンドポイントは受信し 200 を返すが、ドメインへの反映を行わない |

### 認証情報

| パラメータ名 | 指定方法 | 必須 | 形態 | 備考 |
| - | - | - | - | - |
| 署名 | ヘッダー (`X-Line-Signature`) | 必須 | HMAC-SHA256 の Base64 文字列 | raw リクエストボディに対する HMAC-SHA256 を Channel Secret で計算し Base64 エンコードした値を Crier 側で検証する。Caller 別マルチ Bot のため、Caller 解決後に該当 Bot の Channel Secret を取得する |

### レスポンスマッピング (Crier から LINE に返す内容)

- レスポンス形式: HTTP ステータスのみ (ボディなし)

| Crier 側の状況 | レスポンス | 備考 |
| - | - | - |
| 署名検証成功 | HTTP 200 OK | 検証成功後、対象 Caller の Bot 文脈で `unfollow` / `postback` を抽出し、必要なら Pub/Sub に publish して非同期処理に委譲。それ以外のイベントは ack のみ |
| 署名検証失敗 | HTTP 401 Unauthorized | LINE Platform 側で再試行が走る場合がある (規約上は再送保証なし) |
| 重複イベント (Message 集約で `InvalidStateForCommand`) | HTTP 200 OK | Decider の `canTransitionTo` 判定で no-op 扱い |

# 変更履歴

- 著者: lihs
- 最終更新: 2026-05-08

## Open points (LINE 専用 ADR で確定予定)

- LINE Messaging API のプロバイダー採用根拠 (代替: Discord / Telegram / 自前 Bot プラットフォーム)
- Caller 別マルチ Bot の Channel Access Token / Channel Secret の Secret Manager 命名規則
- Webhook 受信時の Caller 解決方式 (URL パス埋込 vs Channel Secret マップ)
- text 以外のメッセージタイプ (Sticker / Image / Template / Flex / Quick Reply) のサポート可否と LineContent VO の拡張
- postback への MessageIdentifier 埋込 (LineContent 拡張時)
- 開発 / テスト環境 (LINE 公式 Bot 検証環境 / ローカル mock の有無)
- Channel Access Token のローテーション運用 (短期トークンと長期トークン)
- LINE 公式アカウント有料プランでの Read receipts API 利用可否
- Suppression List の Crier 集約 ↔ LINE 側 (Bot ブロック解除時の整合) の同期戦略
