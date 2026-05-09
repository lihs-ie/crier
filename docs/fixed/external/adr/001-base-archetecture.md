# タイトル
ADR-001: 通知基盤 crier のベースアーキテクチャ

GCP (Firebase) を前提とした分散 Cloud Run 構成、Firestore EventStore + Outbox パターンによるイベント伝播、Pub/Sub 複数トピックによる優先度付きキュー、Private Service Connect + Cloud Run IAM 認証によるクロスプロジェクト private 化を採用する。

# ステータス
承認済み

# コンテキスト

crier は個人開発アプリケーション群が共通利用する通知基盤で、Email / SMS / Push / Third-party の 4 チャネルを並列に扱う。

ドメインモデル (`docs/fixed/internal/domains/`) と主要ユースケース (`docs/fixed/internal/use-cases/`) は確定済みで、各 UC は `EventStore.appends` / `EventBus.publishes` / `ReadRepository.find` といったポートを呼ぶ契約を持つ。これらをどの GCP サービスで実装するか、サービス分割をどうするか、認証・ネットワークをどう構築するかを本 ADR で確定する必要がある。

主な検討対象と考慮した代替案:

1. **計算リソース**: Cloud Run / GKE / App Engine の比較。GKE は運用負荷が個人開発に過大、App Engine は柔軟性が低い。
2. **応答セマンティクス**: 受付サービスが Caller に応答するタイミングとして、(a) EventStore append + Pub/Sub publish 完了で 200、(b) EventStore append のみで 202 (Outbox)、(c) Pub/Sub publish のみで 200。スケーラビリティと整合性のトレードオフがある。
3. **EventStore 永続化先**: Firestore (NoSQL、アイドル時無料) / Cloud SQL (PostgreSQL、SQL の柔軟性、常時起動コスト) / 混合構成。
4. **優先度付きキュー**: GCP に native priority queue は無い。Pub/Sub 複数トピック / Cloud Tasks 複数キュー / 両方併用。
5. **予約配信**: Cloud Tasks scheduleTime / Pub/Sub ack 遅延 + nack / Firestore + Cloud Scheduler poll。
6. **Outbox 実装**: Firestore + Eventarc + Cloud Functions / 専用 Outbox worker による Firestore polling。
7. **チャネル別 dispatcher の分割粒度**: 4 サービス独立 / 1 サービス統合 / 部分的統合 (Email+SMS と Push と Third-party の 3 サービス)。
8. **ネットワーク + 認証**: 「閉じたネットワーク + 認証不要」が成立するかを調査した結果、Caller 識別が業務要件に組み込まれている (cancel UC の所有者チェック、冪等性キーの caller スコープ、Webhook 通知先の決定) ため認証は必須。GCP のクロスプロジェクト private 化手段として Shared VPC / VPC Network Peering / Private Service Connect (PSC) を比較。

# 決定

## 1. クラウドプラットフォームとコンピュート

GCP (Firebase) を採用し、すべてのコンポーネントを Cloud Run またはサーバーレスサービス (Cloud Functions / Eventarc) で運用する。

理由: アイドル時のインフラコストが個人開発スケールでほぼゼロ (Firestore / Cloud Functions / Pub/Sub いずれも従量課金)、HTTP コンテナを Cloud Run に直接デプロイできる柔軟性、GCP 内サービス間の IAM 連携が標準機能として揃っている。

## 2. サービス分割

以下の構成でサービスを分割する。

- 同期 API: 受付サービス (acceptance-service) 1 つ
- 非同期処理: 検証展開サービス (validation-expansion-service) 1 つ + チャネル別 dispatcher 4 つ (email-dispatcher / sms-dispatcher / push-dispatcher / thirdparty-dispatcher)
- Subscriber: `docs/fixed/internal/domains/subscribers.md` 定義の 5 種 (DispatchCounterUpdater / CallerWebhookNotifier / SuppressionListUpdater / MessageCascadeCanceller / AuditLogger) を独立サービスとしてデプロイする

理由: チャネルごとに外部プロバイダ障害を局所化、各サービスを独立スケール、Subscriber を独立デプロイすることで購読仕様変更の波及範囲を最小化する。

> **Note (2026-05-09 追記)**: 本節の「Subscriber 5 種」記述は ADR-009 §9-6 で 11 種に部分上書き決定済み。Subscriber 共通インターフェースの所在は ADR-011 §11-2 で `crier-subscriber-base` (cross-cutting) として確定。 サービス分割は ADR-013 §13-3 で 1 UseCase = 1 Cloud Run binary / 1 Subscriber = 1 Cloud Run binary に再上書き (受付サービス / 検証展開サービス / 4 dispatcher / Subscriber 11 種は **35 deployable Cloud Run binary** に再構成)。本 ADR-001 のステータス「承認済み」は維持し supersede しない。

## 3. 通信パターン

サービス間連携には Pub/Sub による非同期メッセージングを使用する。Caller アプリ → 受付サービスのみ HTTP 同期通信を使用する。

理由: サービス間で同期 RPC を使用すると結合度が増し、障害伝播・スケール独立性が損なわれる。ドメインイベント駆動でサービスを疎結合に保つことで、Subscriber の追加・変更が他サービスに影響しない。

## 4. 受付サービスの応答セマンティクス: Outbox パターン

受付サービスは Firestore EventStore への append のみを同期実行し、ack 後に 202 Accepted で Caller に応答する。Pub/Sub への publish は Outbox 経由で非同期に実行する。

理由: 受付サービスのレイテンシを Firestore の書き込みのみに律速させ、スループットを最大化する。publish 失敗時の補償は Eventarc / Cloud Functions / Pub/Sub の標準再試行機構に乗せる。Pure Event Sourcing の整合性は EventStore 側で確保され、publish はあくまで配信メカニズムであるためドメイン契約を維持できる。

## 5. データストア: Firestore を EventStore と Read Model に共用

Firestore (Native mode) を以下の用途で共用する。

- EventStore: `/aggregates/{aggregateType}/{aggregateId}/events/{seq}` サブコレクション
- Read Model: 集約ごとのプロジェクションコレクション (`/dispatches`, `/messages`, `/templates`, `/callers` など)
- 楽観的同時実行制御は Firestore トランザクション + 集約 doc の `version` フィールドで実現

理由: アイドル時のコストがゼロ、Eventarc trigger で Outbox を自動化できる、ドキュメント DB のスキーマ柔軟性がドメインモデルの進化に追従しやすい。トランザクションスコープは集約境界に一致するため、ES の不変条件 (expectedVersion チェック) を Firestore トランザクションで実装できる。

## 6. Outbox 実装: Firestore + Eventarc trigger + Cloud Functions

Firestore の events サブコレクションへの document 書き込みを Eventarc が検知し、Cloud Functions (outbox-publisher) を起動して Pub/Sub の `domain-events` トピックに publish する。

理由: サーバレスで完結し、Outbox worker を常時起動させる必要がない。再試行・DLQ は Eventarc / Cloud Functions の標準機能に乗る。

## 7. 優先度付きキュー: Pub/Sub 複数トピック

優先度別に 3 つの Pub/Sub トピック (`dispatch.high` / `dispatch.normal` / `dispatch.low`) を用意する。優先度は送信依頼 (MessageDispatch) 単位で Caller が明示指定する。Outbox publisher は `MessageDispatchReceived` の `priority` フィールドに応じて該当トピックに publish する。検証展開サービスは 3 subscription を保持し、high → normal → low の順に消費する。

理由: GCP には native priority queue が無く、複数トピック分離が標準パターン。Pub/Sub は高スループットに対応し、push subscription で Cloud Run に直結できるため Outbox とも相性が良い。

## 8. 予約配信: Pub/Sub ack 遅延 + nack による再配送

検証展開サービスは Pub/Sub メッセージ内の `schedule.scheduledAt` を判定し、未来時刻なら ackDeadline 延長または nack による再配送で到達時刻まで処理を待機する。

理由: Cloud Tasks の scheduleTime と二重管理にせず、Pub/Sub に処理を集約することで実装を単純化する。長期予約 (Pub/Sub ackDeadline 上限を超えるもの) は本 ADR の対象外とし、別 ADR で代替手段を検討する。

## 9. チャネル別 dispatcher: 4 サービス独立

email-dispatcher / sms-dispatcher / push-dispatcher / thirdparty-dispatcher の 4 つの Cloud Run サービスを独立してデプロイする。各 dispatcher は `channel.{channel}` トピックを購読し、外部プロバイダ呼び出しを担当する。

理由: 外部プロバイダ障害が他チャネルに波及せず、各チャネルの retry policy / rate limit / 監視メトリクスを独立して管理できる。Cloud Run のサービス数増加に伴うデプロイ管理コストは個人開発スケールで許容範囲。

## 10. ネットワークと認証: PSC + Cloud Run IAM

通知基盤を Private Service Connect (PSC) エンドポイントとして公開し、Caller アプリは自プロジェクトの VPC から PSC 経由で接続する。Cloud Run の ingress を internal に設定し、IAM 認証 (`roles/run.invoker`) を有効化する。Caller アプリは自身の Service Account JWT を Authorization ヘッダに付与する。受付サービスは Cloud Run が検証済みの `X-Goog-Authenticated-User-Email` ヘッダから SA email を取得し、Caller 集約 (Firestore) で `CallerIdentifier` に解決する。

理由: 「閉じたネットワーク + 認証不要」は Caller 識別が業務要件 (cancel の所有者チェック、冪等性キーの caller スコープ、Webhook 通知先決定) に組み込まれているため成立しない。PSC により外部公開を完全遮断しつつ、IAM が認証ロジックを肩代わりすることでアプリコードの認証負荷を最小化する。SA email は GCP が偽装不可能と保証するため信頼できる識別子として利用できる。

# 影響

## Positive

- 受付サービスのレイテンシは Firestore append のみに律速され、Caller への応答が高速 (期待: p95 で 100ms 以下)。
- Outbox パターンにより publish 失敗時の補償が Eventarc / Cloud Functions / Pub/Sub の自動再試行に乗り、アプリコードでの補償実装が不要。
- Cloud Run のサービス独立性により、外部プロバイダ障害 (例: SendGrid 障害) が他チャネルに波及しない。
- アイドル時のインフラコストがほぼゼロ。Firestore / Cloud Functions / Pub/Sub すべて従量課金。
- IAM 認証 + PSC で外部公開を完全遮断し、認証ロジックを GCP に肩代わりさせ、アプリコード負荷を最小化する。
- ドメイン契約 (EventStore / EventBus / ReadRepository) は GCP サービスの選定と独立しているため、将来的にデータストアやキューを差し替える際の影響範囲が局所化される。

## Negative

- Firestore は SQL ではないため、Read Model の検索条件 (Criteria) ごとに composite index を事前設計する必要がある (`MessageDispatchReadRepository.search` の caller × status × timeline.createdAt 等)。
- Pub/Sub には native priority がないため、3 トピック分の subscription を検証展開サービスが管理する必要がある。優先度の厳密な preemption は保証されない (high の最後のメッセージが処理中なら normal が先に進む可能性がある)。
- Pub/Sub ack 遅延を予約配信に流用すると、長期予約 (ackDeadline 上限の 7 日を超える予約) は対応できない。長期予約には別解 (Cloud Tasks scheduleTime / Firestore ジョブテーブル + Cloud Scheduler poll) が必要となるが、本 ADR では扱わない。
- クロスプロジェクト PSC + IAM の初期セットアップ (Caller プロジェクトごとの SA 付与、PSC エンドポイント設定) が Caller オンボーディング時に発生する。
- Subscriber を独立サービスにしたため、Pub/Sub subscription のフィルタ式管理が増える (購読対象イベントが増えるたびに Subscriber 側のフィルタを更新)。
- 受付サービスは 202 Accepted で即応するため、Caller は publish 完了の確認には webhook / polling を使う必要がある (これは既存 UC の事後条件と一致しているため新たな問題ではない)。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| サービス分割 (受付 / 検証展開 / dispatcher 4 / Subscriber 5) | Terraform / gcloud で管理されるサービス一覧を CI で検証 | 自動 (Terraform plan diff レビュー + サービス一覧 lint) |
| HTTP は Caller → 受付のみ | Cloud Run の ingress 設定を Terraform で internal 固定、CI で `gcloud run services describe` の ingress を検査 | 自動 |
| 受付サービスは EventStore append のみで応答 | コードレビュー + 受付サービスのコード上で Pub/Sub クライアント import を禁止する ESLint / clippy ルール | 半自動 (lint ルールで禁止 import を検知) |
| Firestore 共用 (他 DB を使わない) | Cloud SQL / Memorystore / BigQuery の利用が発生する場合 ADR を要求、Terraform で他 DB リソース作成を禁止する OPA ポリシー | 自動 (OPA / Terraform sentinel) |
| Outbox publisher が唯一の publish 経路 | 受付サービスや展開サービスのコード上で Pub/Sub publish クライアントの import を禁止 (outbox-publisher のみ許可) | 自動 (lint ルール) |
| 優先度付きトピックは 3 種に固定 (`dispatch.high` / `dispatch.normal` / `dispatch.low`) | Terraform で topic 定義を一元管理、命名規則違反を CI で検査 | 自動 |
| チャネル別 dispatcher は 4 サービス | Terraform リソースカウントの assert | 自動 |
| Cloud Run IAM 認証必須 | `gcloud run services describe` で `--no-allow-unauthenticated` 状態を CI で検査 | 自動 |
| PSC エンドポイント経由のみ受信 | Cloud Run ingress = internal を Terraform で固定 | 自動 |
| Caller 識別は SA email 経由 | 受付サービスのコードレビューで「Authorization ヘッダ独自検証」を禁止、SA email を使う実装に統一 | 半自動 (lint ルール + コードレビュー) |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日: 2026-05-08
- 承認者: lihs
- 最終更新日: 2026-05-09
- 変更点: 初版作成
- 2026-05-09: ADR-009/010/011/012 連動で §2 に脚注追加 (ステータス supersede なし)

## 後続 ADR で扱う項目 (本 ADR の対象外)

- Caller 集約の詳細定義 (SA email → CallerIdentifier マッピング、API キー / Webhook 設定)
- 各チャネル別 dispatcher と外部プロバイダ連携 (SendGrid / Twilio / FCM / LINE Messaging API 等)
- 監査ログの永続化先 (Cloud Logging / BigQuery)
- 観測性ポリシー (SLI/SLO、アラート、保持期間)
- 長期予約配信の代替手段 (Pub/Sub ackDeadline 超過時)
- テンプレート管理 UI / API
- MessageDispatch への priority フィールド追加 (内部ドメインドキュメントの改訂)
