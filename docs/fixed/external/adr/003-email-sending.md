# タイトル
ADR-003: Email チャネル送信 (SendGrid Web API v3 + Event Webhook + Suppression / DNS / Sandbox 統合)

Email チャネルの送信プロバイダーに Twilio SendGrid Web API v3 を採用する。Event Webhook (Delivered / Open / Click / Bounce / SpamReport) を ECDSA 署名検証付きの公開 Cloud Run エンドポイント `email-webhook-receiver` で受信し、Pub/Sub 経由で内部 `EmailWebhookHandler` が Message 集約 / SuppressionList 集約に反映する。Suppression List は Crier の SuppressionList 集約を一次ソースとし、SPF / DKIM / DMARC は Terraform 管理の Cloud DNS で必須化する。Firebase Trigger Email Extension は内部で Cloud Functions マネージドランタイムに依存するため不採用とする。メールテンプレートは Crier の Template 集約のみを使用し、SendGrid Dynamic Templates は使用しない。開発環境は SendGrid Sandbox Mode と Mailpit (ローカル Docker) を併用する。

# ステータス
提案済み

# コンテキスト

ADR-001 で Email を含む 4 チャネルの dispatcher が独立 Cloud Run サービスとして構成されることが確定している。ADR-002 で実装言語が Haskell + Servant + Cloud Run に統一され、Cloud Functions マネージドランタイム不使用が確定している。`docs/fixed/internal/domains/message.md` の `ProviderName` には Email チャネル用 provider として `SendGrid` が既に列挙されており、`EmailContent` (subject / htmlBody / plainBody / preheader) と `EmailSender` / `EmailAddress` の構造も定まっている。`docs/fixed/internal/use-cases/send-message.md` の代替シナリオで「非同期 webhook 経由の Bounced は別 UC: handle-provider-webhook で処理」と言及されているが、その受信パイプラインの設計は未確定である。`docs/fixed/internal/subscribers/suppression-list-auto-update.md` では HardBounce 検出時の SuppressionList 自動登録が定義されているが、`SuppressionPolicy.classifyBounce` の SendGrid errorCode マッピングは未定義のままである。

ADR-001 §1 の「後続 ADR で扱う項目」に「各チャネル別 dispatcher と外部プロバイダ連携 (SendGrid / Twilio / FCM / LINE Messaging API 等)」が挙がっており、本 ADR-003 は Email チャネル分の確定として、送信プロバイダー / Webhook 受信パイプライン / Suppression 連携 / 認証ドメイン (SPF / DKIM / DMARC) / 開発環境を一本化して決定する。

考慮した主な代替案:

1. **メール送信プロバイダー**: GCP / Firebase ネイティブの汎用 Email 送信サービスは存在せず、GCP プロジェクトでは SMTP port 25 がブロックされている。Firebase Trigger Email Extension は Firestore document 変更を Cloud Functions が監視して SMTP サーバ (SendGrid / Mailgun / Mailchimp 等のサードパーティ) に転送する glue であり、それ自体は送信エンジンではない。サードパーティとして SendGrid / Resend / Amazon SES / Mailgun を比較した結果、domain 既載の SendGrid を採用する。
2. **Firebase Trigger Email Extension の利用可否**: ADR-002 §5 で Cloud Functions マネージドランタイム不使用が確定。Trigger Email Extension は Cloud Functions 2nd gen に依存するため不採用とする。
3. **Webhook 購読範囲**: 最小 (Bounced + SpamReport) / 中 (+ Delivered) / フル (+ Open + Click) の 3 段階を比較。domain の `MessageState` が `Delivered` / `Read` / `Clicked` / `Bounced` を保持するため、フルトラッキングを採用してドメインの状態遷移を完全に駆動可能にする。
4. **Webhook 受信エンドポイントの公開度**: ADR-001 §10 の PSC + Cloud Run IAM 認証必須方針と、外部 SaaS からの Webhook 受信は構造的に相反する。Webhook 受信専用 Cloud Run のみ ingress = `all` で公開し、署名検証で SendGrid 由来を保証する例外として確定する。
5. **Webhook 認証**: 署名検証のみ / 署名検証 + Cloud Armor IP allowlist の 2 案。SendGrid は公式 IP range を公開していないため IP allowlist は実質運用不能であり、ECDSA 署名検証単独で確定する。
6. **Suppression List の一次ソース**: Crier の SuppressionList 集約 / SendGrid の Suppression Group / 双方ミラーの 3 案。SMS / Push / LINE / Slack を含むチャネル横断で Crier 集約に集約することで、`SuppressionListUpdater` Subscriber の責務と一貫させる。SendGrid 側 Suppression Group は最終フィルタの安全網としてのみ機能させ、能動同期は本 ADR 範囲外。
7. **メールテンプレートの管理場所**: Crier の Template 集約のみ / SendGrid Dynamic Templates のみ / 双方併用。Crier の Template 集約と SendGrid 側にテンプレートを二重管理する案は同期コストと整合性リスクが大きいため、Crier 集約のみを使用する案を採用。SendGrid には render 後の subject / html / plain / preheader を渡す。
8. **開発 / テスト環境**: SendGrid Sandbox Mode 単独 / Mailpit (Docker) 単独 / 併用の 3 案。本番再現性とオフライン開発の両立から併用を採用。
9. **送信ドメイン認証 (SPF / DKIM / DMARC) のスコープ**: ADR で必須化 / ADR で推奨のみ / ADR 範囲外の 3 案。Sender Reputation の根幹であり Cloud DNS を Terraform で管理することで ADR-001 のコンプライアンス自動化方針 (drift 検出) と整合させるため必須化を採用。

# 決定

## 1. メール送信プロバイダー: Twilio SendGrid Web API v3

Email チャネルの送信は Twilio SendGrid Web API v3 を使用する。

- 送信エンドポイント: `POST https://api.sendgrid.com/v3/mail/send`
- 認証: API Key を `Authorization: Bearer {API_KEY}` ヘッダで付与
- API Key は Secret Manager で管理し、email-dispatcher (Cloud Run) の Workload Identity 経由で参照する

理由: domain の `ProviderName` 値オブジェクトに SendGrid が Email 用 provider として既に列挙済みでドメイン契約と一致する。Web API v3 は Mail Send / Suppression / Sender Authentication / Event Webhook を網羅しており、Free tier (100 通/日) も個人開発スケールで許容範囲。Resend / Amazon SES / Mailgun も比較したが、SendGrid のエコシステムの厚みと domain 整合を優先した。

## 2. 送信クライアント実装: email-dispatcher + servant-client

email-dispatcher (Haskell + Cloud Run、ADR-001 §9 / ADR-002 §1) は ADR-002 §4 の servant-client 直叩き方針に従い、SendGrid Web API v3 を Servant API DSL で型レベル記述して呼び出す。

- API Key 認証 middleware は ADR-002 §4 の GCP ADC 方式とは別系統として実装する
- リトライポリシーは Message 集約の `RetryPolicy` (ADR-001 §9 dispatcher が独立スケール) に従う
- レート制限は SendGrid 側の Quota に応じて email-dispatcher の Cloud Run min-instances / concurrency 設定で調整する

## 3. Firebase Trigger Email Extension: 不採用

Firebase Trigger Email Extension (`firebase/firestore-send-email`) は使用しない。

理由: ADR-002 §5 で Cloud Functions マネージドランタイム不使用が確定しており、Trigger Email Extension は Cloud Functions 2nd gen に依存するため衝突する。Firestore document 変更を契機にメール送信させるパターンは email-dispatcher の Pub/Sub subscription で代替する。

## 4. Webhook 購読イベント: Delivered + Bounced + Spam Report + Open + Click の 5 種

SendGrid Event Webhook で購読するイベントは以下の 5 種に固定する。

| SendGrid event | Crier MessageCommand | Message state 遷移 |
|---|---|---|
| `delivered` | `MarkAsDelivered(at)` | Sent → Delivered |
| `bounce` (`type=bounce` または `type=blocked`) | `MarkAsBounced(at)` | Sent → Bounced |
| `spamreport` | (内部用、SuppressionList に登録) | (HardBounce 相当として終端化) |
| `open` | `MarkAsRead(at)` | Delivered → Read |
| `click` | `MarkAsClicked(at)` | Delivered / Read → Clicked |

未購読: `processed` / `deferred` / `dropped` / `group_unsubscribe` / `unsubscribe`。これらは将来必要になった時点で本 ADR を上書きする別 ADR で拡張する。

## 5. Webhook 受信エンドポイント: 公開 Cloud Run + ECDSA 署名検証

Webhook 受信専用 Cloud Run サービス `email-webhook-receiver` を新設する。

- ingress = `all` (公開)
- Cloud Run IAM 認証 = 無効
- 署名検証: SendGrid 公式の **ECDSA 署名** を `X-Twilio-Email-Event-Webhook-Signature` ヘッダの値と SendGrid から取得した公開鍵で検証する。`X-Twilio-Email-Event-Webhook-Timestamp` ヘッダの値が現在時刻から大きく乖離している場合は再生攻撃として拒否する
- 署名検証は **raw request body** で行う必要があるため、Servant では `Raw` コンビネータまたは `ReqBody '[OctetStream] LBS.ByteString` で生バイトを保持し、parsed JSON とは別経路で取り回す
- 検証失敗時は HTTP 401 を返却し、検証成功時は Pub/Sub `email-webhook-events` トピックに publish して ack のみを返す (受信エンドポイントは速度優先で薄く保つ)

ADR-001 §10 の「PSC + Cloud Run IAM 認証必須」は Caller アプリ → 受付サービスの経路に対する規約であり、外部 SaaS からの Webhook 経路は本 ADR で例外として確定する。

## 6. Webhook 処理パイプライン

Webhook 受信から domain 反映までは以下の 2 段構成とする。

1. `email-webhook-receiver` (公開 Cloud Run): 署名検証のみを行い `email-webhook-events` トピックに publish
2. `EmailWebhookHandler` (内部 Cloud Run、ingress = `internal`、IAM 認証必須): `email-webhook-events` を subscribe し、SendGrid event の `sg_message_id` から `ProviderMessageIdentifier(provider=SendGrid, value=sg_message_id)` を構成して Message を逆引きし、対応する MessageCommand を `decide` に渡して EventStore に append する

重複イベントの扱い: SendGrid Event Webhook は at-least-once 配信のため重複が起こりうる。Message 集約の Decider は `canTransitionTo` 判定で重複遷移を no-op として吸収する (例: `Delivered` 状態で再度 `delivered` event を受けても `MarkAsDelivered` は `InvalidStateForCommand` を返し、Handler は ack のみで終了する)。

## 7. Suppression List: Crier の SuppressionList 集約を一次ソース

`docs/fixed/internal/subscribers/suppression-list-auto-update.md` の方針を踏襲し、Suppression List の一次ソースは Crier の SuppressionList 集約とする。

- email-dispatcher は送信前に `SuppressionListReadRepository.find(address)` を呼び出し、ヒットした場合は `Message.decide(Suppress)` を発行して `Suppressed` 状態 (終端) に遷移させる
- SendGrid 側の Suppression Group / Bypass List は補完専用とし、能動同期は実装しない (Crier 集約でブロックされた送信は SendGrid に到達しないため、SendGrid 側 list は最終フィルタとしてのみ機能する)
- SendGrid Suppression Group との同期 (Crier → SendGrid push) は本 ADR の範囲外とし、必要が生じた時点で別 ADR で確定する

## 8. SuppressionPolicy.classifyBounce の SendGrid マッピング (MVP)

`SuppressionPolicy.classifyBounce(channel, errorCode)` の Email チャネル分は以下のルールで実装する。

| 区分 | 判定条件 |
|---|---|
| HardBounce | SendGrid event の `type` が `bounce` または `blocked`、かつ `reason` または SMTP code が `5.1.1` (User unknown) / `5.1.10` (Recipient address rejected) / `5.7.1` (Permanent rejection) / `5.4.x` (Routing failure) のいずれか |
| HardBounce | SendGrid event の `event` が `spamreport` (SuppressionList に reason `spam_report` で登録) |
| SoftBounce | SMTP code が `4.x.x` 系 (`4.2.0` Mailbox unavailable / `4.5.x` Insufficient storage / `4.7.x` Temporary policy) |
| SoftBounce (デフォルト) | 未知の `errorCode` |

未知の errorCode は保守的に SoftBounce として扱い、audit log に `unknown_bounce_code` として記録する。マッピングの追加は運用フィードバックで継続的に行い、本 ADR の上書きとして別 ADR で確定する。

## 9. API Key と Webhook 検証鍵: Secret Manager 管理

以下の機密情報を Secret Manager に格納し、Cloud Run の Workload Identity 経由で参照する。

| 名前 | 用途 |
|---|---|
| `sendgrid-api-key` | Mail Send / Sender Authentication API の認証 |
| `sendgrid-webhook-public-key` | Event Webhook 署名検証用の ECDSA 公開鍵 (SendGrid 管理画面から取得) |

Terraform で `google_secret_manager_secret` および `google_secret_manager_secret_iam_member` リソースとして管理する。

## 10. 送信ドメイン認証 (SPF / DKIM / DMARC) を必須化

Email 送信に使用するドメインは SendGrid Sender Authentication で認証済みであることを必須とする。Cloud DNS のレコードは Terraform で管理する。

| レコード種別 | 内容 |
|---|---|
| SPF (TXT) | `v=spf1 include:sendgrid.net -all` |
| DKIM (CNAME) | SendGrid 提供の `em####.{domain}` / `s1._domainkey.{domain}` / `s2._domainkey.{domain}` |
| DMARC (TXT) | `v=DMARC1; p=quarantine; rua=mailto:dmarc@{domain}` |

Cloud DNS のレコードは `google_dns_record_set` リソースで管理する。

## 11. 開発 / テスト環境: SendGrid Sandbox Mode + Mailpit 併用

| 環境 | 構成 |
|---|---|
| 本番 (production) | SendGrid 本番 API Key、Sandbox Mode 無効 |
| 検証 (staging) | SendGrid 本番 API Key、`mail_settings.sandbox_mode.enable = true` で送信 (SendGrid 側で validation のみ行い実送信されない) |
| ローカル開発 (development) | Mailpit (Docker) を SMTP / HTTP API 代替として起動。`PROVIDER` 環境変数で email-dispatcher の送信実装を切り替え (`PROVIDER=sendgrid` / `PROVIDER=mailpit`) |
| CI | Mailpit を docker-compose で起動して結合テストを実行 |

Webhook 受信の dev 検証は ngrok もしくは Cloud Run revision の preview URL を SendGrid 管理画面に登録する手順とし、運用ドキュメント側で詳細を記述する (本 ADR では方針のみ確定)。

## 12. メールテンプレート: Crier の Template 集約のみを使用

`docs/fixed/internal/domains/template.md` で定義された Crier の Template 集約をテンプレートエンジンとして使用する。SendGrid Dynamic Templates は使用しない。

email-dispatcher は MessageDispatch の展開時に Crier 側で render された `EmailContent` (subject / htmlBody / plainBody / preheader) を SendGrid Mail Send リクエストの `subject` / `content[type=text/html].value` / `content[type=text/plain].value` / カスタム `headers.X-Preheader` (または `personalizations[].subject` 等の方式) に直接乗せる。SendGrid 側の `template_id` / `dynamic_template_data` は使用しない。

理由: Crier の Template 集約と SendGrid Dynamic Templates の二重管理を避け、テンプレート定義の真実情報源を Crier に集約する。

# 影響

## Positive

- SendGrid Event Webhook の Delivered / Open / Click / Bounce / SpamReport によって domain の `MessageState` (Sent → Delivered → Read → Clicked / Bounced) が完全に駆動できる。
- Suppression List を Crier 集約に一次ソースとして集約することで、Email 以外のチャネル (SMS / Push / LINE / Slack) を含めた suppression 一貫性が保たれる。
- ADR-002 の Cloud Functions 不使用方針と整合 (Trigger Email Extension 不採用)。
- SPF / DKIM / DMARC を Cloud DNS + Terraform で管理することで、ADR-001 のコンプライアンス自動化方針 (drift 検出) と一貫した運用ができる。
- Sandbox Mode と Mailpit の併用により、本番再現性とオフライン開発の両立が可能。
- Crier Template 集約のみを使用することで、テンプレートの真実情報源が一元化され、版管理が単純化する。
- API Key と Webhook 検証鍵を Secret Manager に集約することで、ローテーション運用と監査が容易になる。

## Negative

- `email-webhook-receiver` は ADR-001 §10 の PSC + IAM 認証方針の **例外** として公開エンドポイントとなる。署名検証で代替するが、攻撃面は増える。
- ECDSA 署名検証に raw request body が必要なため、Servant の標準的な JSON parsing と別経路の middleware を実装する初期コストが発生する。
- SendGrid Suppression Group との能動同期を実装しないため、稀に Crier 集約をすり抜けた送信があった場合は SendGrid 側 Suppression が最終フィルタとして機能する。運用上の盲点となりうる。
- Crier Template 集約のみを使用するため、SendGrid Dynamic Templates の AB テスト機能 / 編集 UI は享受できない。個人開発スケールでは許容する。
- Mailpit はローカル送信検証に閉じるため、Webhook 配信の動作確認は SendGrid 環境または別 mock で行う必要がある。
- SendGrid 公式 IP range が非公開のため、Cloud Armor IP allowlist による多層防御は採用できない。
- `SuppressionPolicy.classifyBounce` の SendGrid errorCode マッピングは MVP では限定的で、未知 code は保守的に SoftBounce 扱いとなるため、HardBounce が SoftBounce として扱われる初期不一致が発生しうる (audit log で検知し改善する)。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| Email 送信は SendGrid Web API v3 のみ (他プロバイダの直接呼び出し禁止) | hlint カスタムルール (`Network.Mail.SMTP` / `Network.Mailgun.*` / `Network.AmazonSES.*` / `Network.Resend.*` 等の import を error 設定で禁止) | 自動 |
| Firebase Trigger Email Extension を使用しない | Terraform で `google_firebaseextensions_*` リソースの `firebase/firestore-send-email` 利用を OPA / sentinel ポリシーで禁止 | 自動 |
| `email-webhook-receiver` は raw body で ECDSA 署名検証する | コードレビュー + 共通モジュール `Crier.Email.Webhook.Verify` に署名検証を集約、Webhook handler が直接 JSON parse する経路を hlint で禁止 | 半自動 |
| Suppression List は Crier 集約を一次ソース | email-dispatcher の送信前チェックで `SuppressionListReadRepository.find` 呼出があることをコードレビューで確認、send-message UC の precondition を仕様 (Specification) として明示 | 半自動 |
| SendGrid API Key と Webhook 検証鍵は Secret Manager 経由でのみ参照 | Terraform で `google_secret_manager_secret` リソース必須、環境変数への直接埋め込み (`SENDGRID_API_KEY=SG.xxx` 等) を CI で grep 検知 | 自動 |
| SPF / DKIM / DMARC レコードが Cloud DNS で管理されている | Terraform で `google_dns_record_set` リソース必須、`dig +short TXT {domain}` の出力を CI で assert | 自動 |
| 送信ドメインの DKIM 検証が SendGrid 側で `valid` 状態 | SendGrid Sender Authentication API (`/v3/whitelabel/domains`) を CI から定期 polling し、`valid=true` を assert | 自動 |
| Cloud Run ingress 設定: `email-webhook-receiver` のみ `all`、それ以外は `internal` | Terraform で各 Cloud Run サービスの ingress 設定を OPA で検査 (`email-webhook-receiver` のみ `all` を許可するホワイトリスト方式) | 自動 |
| Sandbox Mode は staging 環境でのみ有効化される | 環境変数 `SENDGRID_SANDBOX=true` の設定を Terraform で staging 環境限定にする | 自動 |
| ローカル開発で Mailpit (Docker) を使用する | `docker-compose.yml` に `mailpit` サービスが定義されていることを CI で検査、`README.md` の手順記載 | 半自動 |
| Webhook 購読イベントは Delivered / Bounced / SpamReport / Open / Click の 5 種に固定 | SendGrid Mail Settings API を CI から polling し、購読フラグの状態を assert | 自動 |
| Crier Template 集約のみを使用 (SendGrid Dynamic Templates 不使用) | SendGrid Mail Send リクエスト型に `template_id` フィールドを含めない型定義を hlint / 型レベルで強制、リクエスト構築箇所のコードレビュー | 自動 |
| Webhook 処理は 2 段構成 (`email-webhook-receiver` → Pub/Sub → `EmailWebhookHandler`) | Terraform で 2 つの Cloud Run サービスと 1 つの Pub/Sub topic / subscription が定義されていることを assert、`email-webhook-receiver` のコードに EventStore 直接書込を持たないことを hlint で禁止 | 自動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日:
- 承認者: lihs
- 最終更新日: 2026-05-08
- 変更点: 初版作成

## 後続 ADR / 別作業で扱う項目 (本 ADR の対象外)

- `docs/fixed/internal/use-cases/handle-provider-webhook.md` の起票 (本 ADR で受信パイプラインを確定したが、UC 設計書として別途記述)
- `docs/fixed/internal/acl/message/email.md` の埋め込み (SendGrid Mail Send / Event Webhook のリクエスト・レスポンスマッピングを ACL テンプレに従って記述)
- SendGrid Suppression Group との同期方針 (Crier → SendGrid push の自動化、または手動運用)
- 他チャネル ADR (SMS / Push (FCM / APNs) / LINE / Slack) の起票 — 本 ADR は Email 専用
- DKIM Key Rotation の運用手順 (SendGrid 側のキー更新時の Cloud DNS 反映)
- `SuppressionPolicy.classifyBounce` の errorCode マッピング更新フロー (運用ドキュメント)
- メール本文の i18n / 多言語テンプレート展開 (Template 集約の拡張)
- メール添付ファイル / Multipart 対応の要否 (現状は subject / html / plain / preheader のみ)
