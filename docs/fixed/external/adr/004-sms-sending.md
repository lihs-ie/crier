# タイトル
ADR-004: SMS チャネル送信 (Plivo Messaging API + Status Callback Webhook)

SMS チャネルの送信プロバイダーに Plivo Messaging API を採用し、Status Callback (delivered / undelivered / failed) を HMAC-SHA256 署名検証付きの公開 Cloud Run エンドポイント `sms-webhook-receiver` で受信して Pub/Sub 経由で Message 集約 / SuppressionList 集約に反映する。Cuenote SMS 等の国内キャリア直結型 (到達率 99% 以上 / 6〜8 円/通) が最も望ましいが、純粋な個人 (法人 / 個人事業主届出なし) では契約困難なため、個人クレジットカードで契約可能で Twilio より安価な Plivo を採用し、国内到達率は 95% 程度を許容する。OTP / パスワードリセット等のクリティカル用途では Email (ADR-003 SendGrid) を優先し、SMS は補助通知としての位置づけとする。海外送信は本 ADR の対象外で、必要時に別 ADR で複数 provider routing を確定する。

# ステータス
提案済み

# コンテキスト

ADR-001 で SMS dispatcher が Cloud Run の独立サービスとして構成されることが確定している。ADR-002 で実装言語が Haskell + Servant に統一され、Cloud Functions マネージドランタイム不使用が確定している。`docs/fixed/internal/domains/message.md` の `ProviderName` 値オブジェクトには SMS 用 provider として `Twilio` が暫定列挙されているが、本 ADR-004 で費用と契約条件の検討の結果として **Plivo** を採用するため、`ProviderName` の variant を `Plivo` に変更する必要がある (ドメイン側修正は本 ADR とは別作業)。

ADR-001 §1 の「後続 ADR で扱う項目」に「各チャネル別 dispatcher と外部プロバイダ連携 (SendGrid / Twilio / FCM / LINE Messaging API 等)」が挙がっており、本 ADR-004 は SMS チャネル分の確定として、送信プロバイダー / Status Callback Webhook 受信パイプライン / Suppression 連携 / Sender ID 戦略 / 開発環境を一本化して決定する。

検討した代替案:

1. **Twilio**: グローバル aggregator の老舗。日本宛 SMS は国際送信扱いで $0.075〜0.10/通 (10〜15 円/通) と高い。個人クレジットカードでの契約は容易だが、コスト面で本プロジェクトの個人開発スケール (月 1,000 通未満) でも許容しがたい (不採用)
2. **AWS SNS / End User Messaging**: 価格は中庸 ($0.04〜0.06/通)。ただし ADR-001 で GCP / Firebase 中心の構成が確定しており、AWS への横断クラウド依存が二重化する。IAM 連携やクロスクラウドネットワーキングの追加コストが個人開発スケールで過大 (不採用)
3. **国内キャリア直結型 (Cuenote SMS / NTT 空電プッシュ / KDDI Message Cast)**: 国内 4 キャリア (docomo / au / SoftBank / 楽天モバイル) と直接接続するため到達率が 98〜99.9% と最高水準。料金も 6〜8 円/通と最安。ただし契約には法人登記書または個人事業主届の提出による事業実態確認が必須で、純粋な個人 (届出なし) では契約困難。本プロジェクトの開発主体 (個人開発、開業届なし) では現時点で契約 hurdle が高い (現時点不採用、将来移行候補として残す)
4. **Vonage (旧 Nexmo)**: 個人クレカで契約可、Free credit あり、日本市場での企業実績あり (Paidy など)。Pay-as-you-go モデル。ただし価格が公開ページに明示されておらず商談ベース、API は Plivo より企業寄りで個人開発のシンプルさで劣る (不採用)
5. **Plivo**: 個人クレジットカードで Trial 契約から即時開始可能、Twilio の約 37% 安 (US 比較、日本宛は要 console 確認)、API は Twilio 互換でシンプル、Status Callback Webhook 対応、グローバル aggregator のため将来の海外送信にも対応可能 (採用)

主な検討論点と用意したターゲット要件:

- **コスト**: 月 1,000 通未満の個人開発スケールで、月額固定費を最小化する従量課金プラン
- **国内到達率**: 当初 99% 以上を希望していたが、純粋個人で国内キャリア直結型が契約困難なため 95% 程度を許容する形に転じた
- **個人契約のしやすさ**: 法人登記書 / 開業届を要求しない契約形態が必須
- **将来性**: 海外送信が必要になった場合に provider 追加で対応できる設計余地を残す
- **ADR-001 整合性**: GCP 中心のインフラ方針と相反しない (Plivo は SaaS HTTP API のため整合)
- **ADR-003 整合性**: Email/SendGrid Event Webhook の「公開 Cloud Run + 署名検証 + Pub/Sub 経由の非同期処理」 パターンを踏襲する

# 決定

## 1. メール送信プロバイダー: Plivo Messaging API

SMS チャネルの送信は Plivo Messaging API を使用する。

- 送信エンドポイント: `POST https://api.plivo.com/v1/Account/{auth_id}/Message/`
- 認証: HTTP Basic Auth (Auth ID + Auth Token)
- Auth ID および Auth Token は Secret Manager で管理し、sms-dispatcher (Cloud Run) の Workload Identity 経由で参照する
- Trial Account から開始し、production 化は同一 Account の昇格で行う

理由: 純粋な個人で個人クレカで即契約可能、Twilio より安価、API は Twilio 互換でシンプル、Status Callback Webhook で配送状態を取得可能。Cuenote SMS / 空電プッシュ / KDDI Message Cast の国内キャリア直結型は到達率と価格で優位だが、本プロジェクトの開発主体が個人 (届出なし) のため契約条件で除外。

## 2. 送信クライアント実装: sms-dispatcher + servant-client

sms-dispatcher (Haskell + Cloud Run、ADR-001 §9 / ADR-002 §1) は ADR-002 §4 の servant-client 直叩き方針に従い、Plivo Messaging API を Servant API DSL で型レベル記述して呼び出す。

- HTTP Basic Auth の middleware は ADR-002 §4 の GCP ADC 方式とは別系統として実装する
- リトライポリシーは Message 集約の `RetryPolicy` に従う
- レート制限は Plivo Account の Quota に応じて sms-dispatcher の Cloud Run min-instances / concurrency 設定で調整する

## 3. Caller 別マルチ Account 構成

LINE / Slack / Push (各 ACL で確定済み) と同スタンスで、Plivo Account を Caller 別マルチ構成とする。

- Caller 別に Plivo Account (または Subaccount) を割り当てる
- 各 Caller の Auth ID + Auth Token を Caller 集約に紐付け、Secret Manager で個別に管理する
- 現時点では Caller = 開発者本人 (lihs) のみのため当面 1 Account で運用するが、将来 Caller が増加した際に Plivo Subaccount 機能を Caller 単位で発行する設計とする

## 4. Status Callback (Webhook) を設置する

Email/SendGrid Event Webhook (ADR-003 §5) と同スタンスで、Plivo Status Callback Webhook を受け取る公開エンドポイントを設置する。

- 専用 Cloud Run サービス `sms-webhook-receiver`
- ingress = `all` (公開)
- Cloud Run IAM 認証 = 無効
- 署名検証: Plivo 公式の **HMAC-SHA256 署名** を `X-Plivo-Signature-V3` ヘッダの値と Auth Token で検証する。`X-Plivo-Signature-V3-Nonce` も併用して再生攻撃を防止する
- 検証失敗時は HTTP 401 を返却し、検証成功時は Pub/Sub `sms-webhook-events` トピックに publish して ack のみを返す (受信エンドポイントは速度優先で薄く保つ)
- ADR-001 §10 の「PSC + Cloud Run IAM 認証必須」は外部 SaaS からの Webhook 経路に対する例外として ADR-003 と同じく扱う

## 5. Webhook 処理パイプライン

Webhook 受信から domain 反映までは以下の 2 段構成とする (ADR-003 §6 と同型)。

1. `sms-webhook-receiver` (公開 Cloud Run): 署名検証のみを行い `sms-webhook-events` トピックに publish
2. `SMSWebhookHandler` (内部 Cloud Run、ingress = `internal`、IAM 認証必須): `sms-webhook-events` を subscribe し、Plivo の `MessageUUID` から `ProviderMessageIdentifier(provider=Plivo, value=MessageUUID)` を構成して Message を逆引き、対応する MessageCommand を `decide` に渡して EventStore に append する

`MessageStatus` のドメイン反映:

| Plivo `Status` | Crier MessageCommand | Message state 遷移 |
|---|---|---|
| `queued` / `sending` / `sent` | (反映なし、ack のみ) | 送信 API レスポンスで Sent 確定済みのため重複防止 |
| `delivered` | `MarkAsDelivered(at)` | Sent → Delivered |
| `undelivered` | `MarkAsBounced(at)` | Sent → Bounced (`SuppressionPolicy.classifyBounce` で HardBounce / SoftBounce 判定) |
| `failed` | `MarkAsBounced(at)` | Sent → Bounced (errorCode 確認後 SuppressionList へ反映) |

重複イベントは Decider の `canTransitionTo` 判定で no-op として吸収する。

## 6. Sender ID / From フィールド

Plivo console で購入した **Long code (E.164 形式の電話番号)** を `From` フィールドに設定して送信する。

- Alphanumeric Sender ID (英数字の Sender ID) は日本宛では制限が多く採用しない
- Long code は Plivo console で月額 + 通信料の購入が必要
- Caller 別マルチ Account 構成のため、Caller ごとに固有の Long code を Plivo console で購入する想定 (Caller マルチ Account 構成と整合)

## 7. Suppression List 連携: Crier の SuppressionList 集約を一次ソース

ADR-003 (Email) と同様に、`docs/fixed/internal/subscribers/suppression-list-auto-update.md` の方針を踏襲し、SMS の Suppression List 一次ソースは Crier の SuppressionList 集約とする。

- sms-dispatcher は送信前に `SuppressionListReadRepository.find(message.address)` を呼び出し、ヒットした場合は `Message.decide(Suppress)` を発行して `Suppressed` 状態に遷移させる
- 送信レスポンスの永続失敗 errorCode (Plivo の `code 405xxx` 系の HardBounce 相当) および Status Callback の `failed` MessageStatus + ErrorCode (恒久失敗) を `SuppressionListUpdater` が SuppressionList に登録する
- Plivo 側の Suppression API への能動同期は本 ADR の範囲外 (将来 ADR で別途検討)

## 8. SuppressionPolicy.classifyBounce の Plivo マッピング (MVP)

`SuppressionPolicy.classifyBounce(channel, errorCode)` の SMS チャネル (Plivo) 分は以下のルールで実装する。

| 区分 | 判定条件 |
|---|---|
| HardBounce | Plivo errorCode が `400` (Invalid number) / `405` (Number unsupported) / `410` (Gone / Absent subscriber) / `500` (Subscriber barred) などの恒久失敗系 |
| SoftBounce | Plivo errorCode が `408` (Request timeout) / `502` (Routing error) / `503` (Service unavailable) などの一時失敗系 |
| SoftBounce (デフォルト) | 未知の errorCode |

未知の errorCode は保守的に SoftBounce として扱い、audit log に記録する。マッピングの追加は運用フィードバックで継続的に行う。

## 9. 認証情報と Secret 管理

以下の機密情報を Secret Manager に格納し、Cloud Run の Workload Identity 経由で参照する。

| 名前 | 用途 |
|---|---|
| `plivo-auth-id-{caller_identifier}` | Plivo HTTP Basic Auth の Auth ID (Caller 別) |
| `plivo-auth-token-{caller_identifier}` | Plivo HTTP Basic Auth の Auth Token + Status Callback 署名検証鍵 (Caller 別) |

Terraform で `google_secret_manager_secret` および `google_secret_manager_secret_iam_member` リソースとして管理する。

## 10. 国内到達率の許容範囲: 95% 程度

国内到達率の目標は **95% 程度** とする。

- 国内キャリア直結型 (Cuenote SMS の 99.9%) は本プロジェクトの契約条件で取得不可
- グローバル aggregator (Plivo) では国際 SS7 経路や国内キャリアフィルタリングにより到達率が低下しうる
- **OTP / パスワードリセット / 重要な代金通知などのクリティカル用途では Email (ADR-003 SendGrid) を優先し、SMS は補助通知としての位置づけとする**
- 将来、開発主体が個人事業主届出 / 法人化を行った段階で国内キャリア直結型への移行を別 ADR で再検討する

## 11. 開発 / テスト環境

| 環境 | 構成 |
|---|---|
| 本番 (production) | Plivo 本番 Auth ID + Auth Token、本番 Long code |
| 検証 (staging) | Plivo Trial Account の test credentials で擬似送信 (Plivo は Trial credit を提供) |
| ローカル開発 (development) | Plivo Trial Account の test credentials を環境変数で切り替え (`PLIVO_MODE=test`) |
| CI | Plivo Trial Account の test credentials で結合テストを実行 |

Status Callback の dev 検証は ngrok もしくは Cloud Run revision の preview URL を Plivo console に登録する手順とし、運用ドキュメントで詳細を記述する。

## 12. ProviderName ドメインの変更

ドメイン側 (`docs/fixed/internal/domains/message.md`) の `ProviderName` value object で SMS 用 provider を `Twilio` から `Plivo` に変更する必要があるが、本 ADR-004 はその意思決定を確定するのみで、ドメイン書き換えは別タスクで実施する (本 ADR の「後続 ADR / 別作業で扱う項目」 参照)。

# 影響

## Positive

- 個人クレカで即契約可能、開業届出 / 法人化を待たずに SMS dispatcher の開発と運用を開始できる。
- Twilio より安価 (US 比 37% 安、日本宛は要 console 確認) で、月 1,000 通未満の個人開発スケールでコスト管理が容易。
- API が Twilio 互換でシンプル、ドキュメントも充実しているため Servant API DSL での型記述が容易。
- Status Callback Webhook で delivered / undelivered / failed を取得でき、ドメインの `MessageState` (Sent → Delivered / Bounced) 遷移を駆動できる。
- グローバル aggregator のため、将来海外送信が必要になった場合に同一 provider で routing 拡張が可能。
- Email/SendGrid (ADR-003) と Webhook 受信パイプラインのアーキテクチャを踏襲できるため、共通モジュールを再利用できる。

## Negative

- **国内到達率は 95% 程度** (国内キャリア直結型の 99.9% を取れない)。OTP / クリティカル通知用途では Email を優先する補助手段が必要。
- 日本市場実績の公開情報は Vonage / Twilio より少なく、運用上の注意点 (キャリア固有の挙動など) は実運用で蓄積する必要がある。
- 日本宛 SMS の正確な料金が Plivo 公開ページに明示されていない (要 console 確認)。月額コストの予測精度が初期段階で低い。
- Long code 購入が必要 (Plivo console で月額固定費 + 通信料の組み合わせ)。Caller 別マルチ Account 構成では Caller ごとに Long code を購入するため、Caller 増加時の固定費が線形に増える。
- Cuenote SMS への将来移行は別 ADR で再検討が必要であり、移行時に sms-dispatcher / ACL / Suppression マッピングの書き換えが発生する。
- Plivo の Trial → Production 昇格に審査が含まれる場合があり、純粋個人 (届出なし) でも審査落ちのリスクが残る (公開情報からは詳細不明)。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| SMS 送信は Plivo Messaging API のみ (他プロバイダの直接呼び出し禁止) | hlint カスタムルール (`Network.Twilio.*` / `Network.Vonage.*` / `Network.AmazonSNS.*` 等の import を error 設定で禁止) | 自動 |
| Plivo Auth ID / Auth Token は Secret Manager 経由でのみ参照 | Terraform で `google_secret_manager_secret` リソース必須、環境変数への直接埋込を CI で grep 検知 | 自動 |
| `sms-webhook-receiver` は HMAC-SHA256 署名検証する | コードレビュー + 共通モジュール `Crier.SMS.Webhook.Verify` に署名検証を集約、Webhook handler が直接 form parse する経路を hlint で禁止 | 半自動 |
| OTP / パスワードリセット等のクリティカル通知は Email を優先 | UC 設計書 (`docs/fixed/internal/use-cases/`) でクリティカル通知は SMS チャネルを使わない方針を明示、コードレビューで横断検査 | 半自動 |
| Cloud Run ingress 設定: `sms-webhook-receiver` のみ `all`、それ以外は `internal` | Terraform で各 Cloud Run サービスの ingress 設定を OPA で検査 (`sms-webhook-receiver` のみ `all` を許可するホワイトリスト方式) | 自動 |
| Plivo Trial / Production 切替は環境変数で制御 | Terraform で staging / production の環境変数を分離、`PLIVO_MODE=test` を staging 限定にする | 自動 |
| Suppression List は Crier 集約を一次ソース | sms-dispatcher の送信前チェックで `SuppressionListReadRepository.find` 呼出があることをコードレビューで確認 | 半自動 |
| Sender ID は Plivo console で購入した Long code (E.164) を使用 | `From` フィールドの値が `^\+[1-9][0-9]{7,14}$` 形式 (E.164) であることを送信時 validation で assert | 自動 |
| Webhook 処理は 2 段構成 (`sms-webhook-receiver` → Pub/Sub → `SMSWebhookHandler`) | Terraform で 2 つの Cloud Run サービスと 1 つの Pub/Sub topic / subscription が定義されていることを assert、`sms-webhook-receiver` のコードに EventStore 直接書込を持たないことを hlint で禁止 | 自動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日:
- 承認者: lihs
- 最終更新日: 2026-05-08
- 変更点: 初版作成

## 後続 ADR / 別作業で扱う項目 (本 ADR の対象外)

- `docs/fixed/internal/domains/message.md` の `ProviderName` で SMS 用 provider を `Twilio` から `Plivo` に変更する作業
- `docs/fixed/internal/acl/message/sms.md` の Twilio 仕様から Plivo 仕様への書き換え (現在 Twilio で記述されているため Plivo Messaging API のリクエスト / レスポンス / Webhook フィールドにマッピングし直す)
- 将来の Cuenote SMS 等の国内キャリア直結型への移行 (個人事業主届出または法人化のタイミングで再 ADR 起票)
- 海外送信が必要になった場合の Twilio / Vonage 併用 routing 設計 (`address.country` ベースの routing)
- Inbound SMS (ユーザーからの返信受信、STOP / HELP キーワード処理) への対応
- MMS (画像 / 動画送信) や RCS (リッチコミュニケーションサービス) への対応 — `SMSContent` への媒体フィールド拡張要否
- 国内到達率向上の追加対策 (Plivo の routing オプション、Sender ID 戦略、複数 Long code の負荷分散)
- Plivo の正確な日本宛料金確認と月額コスト予測の精緻化
- Plivo Subaccount を Caller 単位で発行する手順と Caller オンボーディングフロー
- Plivo Trial → Production 昇格時の審査対策 (純粋個人での昇格可否確認)
