# タイトル
ADR-009: Bounded Context ベースのサービス分解

通知基盤 crier のコンポーネント構成を 6 つの Bounded Context (Dispatch / Delivery / CallerManagement / TemplateManagement / SuppressionAndOptOut / WebhookIngestion) と利用者層 (Caller / Operator / ExternalProvider) の両軸乗積で確定し、横断インフラ層 (outbox-publisher / audit-log-record-subscriber) を独立配置する。本 ADR で ADR-001 §2 の「Subscriber 5 種」記述を 11 種に部分上書きする。

# ステータス
提案済み

# コンテキスト

ADR-001 で GCP (Firebase) + Cloud Run + Firestore EventStore + Pub/Sub + Outbox + PSC+IAM のベースアーキテクチャが確定し、ADR-002 で Haskell + Servant + Terraform の技術スタックが確定済みである。ADR-003〜008 で個別チャネル / 集約に関する詳細決定も進んでいる。

しかし、現状の ADR 群と内部設計書 (`docs/fixed/internal/`) の間には以下の欠損・不整合がある。

1. ADR-001 §2 は「Subscriber 5 種 (DispatchCounterUpdater / CallerWebhookNotifier / SuppressionListUpdater / MessageCascadeCanceller / AuditLogger) を独立サービスとしてデプロイ」と記述しているが、`docs/fixed/internal/subscribers/` に確定済みの Subscriber は実際 **11 種** あり、`caller-pii-retention-purge` / `message-enqueue` / `message-retry-schedule` / `opt-out-list-archive` / `suppression-list-archive` / `suppression-list-auto-update` / `system-automatic-archive` の 7 種が ADR-001 で言及されていない。
2. ADR-003 / ADR-004 で参照される `email-webhook-receiver` / `sms-webhook-receiver` (公開 HTTPS) のコンポーネント位置が ADR 群でまとめて棚卸しされていない。
3. Operator 向け admin API (register-caller / search-message / search-caller / edit-caller / operator-archive-caller / operator-purge-caller-pii / operator-purge-suppression-entries) と Caller 向け Template / Dispatch CRUD API、Caller 自身の archive 経路 (`archive-caller` UC) が同一サービスに混在するか分離するかの方針が未確定。
4. Outbox publisher (ADR-001 §6) と AuditLogger Subscriber が、各 Bounded Context のいずれかに属するのか、横断インフラとして独立するのかの位置付けが未確定。

`docs/fixed/internal/domains/` 10 ファイル、`docs/fixed/internal/use-cases/` 23 ファイル、`docs/fixed/internal/subscribers/` 11 ファイルがドメインとして確定したため、ドメインを軸にコンポーネントを完全に棚卸しし、ADR-001 §2 の不整合を上書き解消する必要が生じている。

主な検討対象と考慮した代替案:

1. **分割粒度**: 集約ベース (集約ごとに 1 サービス) / Bounded Context ベース / 責務ベース (受付・検証展開・dispatcher・Subscriber の処理境界軸)。集約ベースは SuppressionList と OptOutList の重複ロジックを別サービスに分散させてしまい、責務ベースは ADR-001 延長で Subscriber 11 種を表現しきれない。
2. **利用者層との組み合わせ**: BC × 利用者層の両軸乗積 / BC ごとに 1 サービスで内部 route 分け / 利用者ごとに 1 サービスで内部 BC 分け。BC ごと統合は 1 サービスに Caller IAM と Operator IAM が混在し権限漏洩面が広がる。利用者ごと統合は BC 境界がコード上で曖昧化する。
3. **dispatcher 粒度**: チャネルごと 4 サービス / 1 統合 dispatcher / プロバイダ単位 6 以上 (FCM と APNs を分離するなど)。1 統合は外部プロバイダ障害が他チャネルに波及する。プロバイダ単位は個人開発スケールでサービス数が過剰。
4. **Subscriber デプロイ単位**: 11 独立 / ドメイン横断グルーピング / 1 つの subscriber-runner。グルーピングと 1 runner はスケール独立性と障害分離を犠牲にし、ADR-001 §2 の「独立サービスとしてデプロイ」方針からも外れる。
5. **Outbox / AuditLogger の帰属**: 横断インフラ層 / 集約ごと分散 Outbox + AuditLogger を CallerManagement BC に / Outbox は横断 + AuditLogger は CallerManagement。Outbox を集約ごと分散させると Eventarc trigger を集約数だけ設定する必要があり、ADR-001 §6 の「Firestore + Eventarc + Cloud Run で Outbox を一元化」方針と矛盾する。AuditLogger は全 DomainEvent を購読する横断責務であり、特定集約に紐付けると BC 境界の意味を弱める。

# 決定

## 9-1. Bounded Context を 6 つに確定する

| Bounded Context | 主たる集約 | 責務 |
|---|---|---|
| Dispatch | MessageDispatch | Caller からの送信依頼受領、検証、展開、キャンセル、Dispatch 単位のカウンタ集計 |
| Delivery | Message | 個別 Message のキュー投入、チャネル別配信実行、リトライスケジュール、Message 状態遷移 |
| CallerManagement | Caller | Caller 登録 / 編集 / 本人 archive / Operator override archive / 自動 archive / Webhook 通知発信 / PII 消去 |
| TemplateManagement | Template | Template の Draft / Active / Archived ライフサイクル管理、変数定義、束縛検証 |
| SuppressionAndOptOut | SuppressionList, OptOutList | Caller × Channel 単位の配送不可リスト・購読停止リスト管理、自動更新、連鎖 archive |
| WebhookIngestion | (集約なし、translation only) | 外部プロバイダ Webhook の受信、署名検証、正規化、内部 Pub/Sub への中継 |

Audit は独立 BC 化しない。AuditLogger は全 DomainEvent を購読する横断責務であり、特定集約に紐付かないため §9-5 で定義する横断インフラ層に配置する。

## 9-2. BC × 利用者層の両軸乗積で API サービスを分離する

利用者層 (3 種) の認証境界は以下のとおり相互に分離する。

| 利用者層 | ingress / 認証 |
|---|---|
| Caller (利用アプリ) | PSC + Cloud Run IAM。Caller の Service Account JWT を `Authorization` ヘッダで付与し、`X-Goog-Authenticated-User-Email` から SA email を取得して `CallerIdentifier` に解決する (ADR-001 §10 を踏襲) |
| Operator (運用者) | PSC + Cloud Run IAM。Caller 用 SA とは別の Operator 用 SA / 人間 IAM プリンシパルに `roles/run.invoker` を付与する。Caller サービスとの IAM バインディングは交差させない |
| ExternalProvider (Webhook) | 公開 HTTPS。Cloud Run ingress を `INGRESS_TRAFFIC_ALL` に設定し、認証はプロバイダ署名検証 (SendGrid ECDSA / Plivo HMAC-SHA256) でアプリ層が担う (ADR-003 / ADR-004 を踏襲) |

API サービスは BC × 利用者層の両軸の組合せで分離する。両軸が交差しないセル (例: Operator が dispatch を直接書き換える UC は現状未定義) はサービスを生成しない。サービス命名規則は `{利用者層プレフィックス}-{BC または機能}-{api|service|subscriber|dispatcher|receiver}` とする (例: `caller-dispatch-api`, `operator-caller-api`, `email-webhook-receiver`)。

## 9-3. dispatcher は ADR-001 §9 を継承し 4 サービス独立を維持する

`email-dispatcher` / `sms-dispatcher` / `push-dispatcher` / `thirdparty-dispatcher` の 4 つを独立 Cloud Run サービスとしてデプロイする。`push-dispatcher` 内で FCM と APNs を、`thirdparty-dispatcher` 内で LINE と Slack を扱う。

## 9-4. Subscriber 11 種を独立 Cloud Run サービスとしてデプロイする

`docs/fixed/internal/subscribers/` 配下の 11 ファイルそれぞれに対し独立 Cloud Run サービスを 1:1 で割り当てる。Pub/Sub subscription / フィルタ式は Subscriber ごとに独立管理する。

> **Note (2026-05-09 追記、 ADR-013 連動)**: 11 deployable Cloud Run binary は **維持**。 ただし「独立 cabal package として 11 個」 の含意は ADR-013 §13-3 で「横断 audit-log-record-subscriber のみ独立 cabal package、 残 10 個は所属 BC main cabal package 内の executable stanza として定義」 に上書き。 Subscriber 共通インターフェース基底 `crier-subscriber-base` (cross-cutting) は ADR-011 §11-2 から維持。

## 9-5. 横断インフラ層を独立で位置付ける (BC に属さない)

以下 2 サービスは 6 BC のいずれにも属さない「横断インフラ層」として配置する。

- `outbox-publisher` (Eventarc が Firestore events サブコレクションを検知して起動する Cloud Run。Pub/Sub `domain-events` トピックに publish する。ADR-001 §6 の「Cloud Functions」表記は ADR-002 で Cloud Run に再解釈されたため、本 ADR でも Cloud Run として記述する)
- `audit-log-record-subscriber` (Pub/Sub `domain-events` を購読し全 DomainEvent を監査ログに記録する。`docs/fixed/internal/subscribers/audit-log-record.md` を実装する)

## 9-6. ADR-001 §2 の Subscriber 記述を本 ADR で部分上書きする

ADR-001 §2 の「Subscriber 5 種 (DispatchCounterUpdater / CallerWebhookNotifier / SuppressionListUpdater / MessageCascadeCanceller / AuditLogger) を独立サービスとしてデプロイする」記述は、本 ADR-009 §9-7 の Subscriber 11 種 (内 1 種は横断インフラの `audit-log-record-subscriber`、残る 10 種は 6 BC のいずれかに帰属) で上書きする。ADR-001 §2 の他の決定 (受付サービス 1 / 検証展開サービス 1 / dispatcher 4 の構成) は本 ADR で維持する。ADR-001 自体のステータスは「承認済み」を維持し、supersede はしない (本 ADR の §9-1〜§9-7 が ADR-001 §2 の Subscriber 部分を上書きする旨を ADR-001 側に脚注で追記するフォローアップタスクは別途 §備考に記載する)。

## 9-7. 全コンポーネント棚卸し表 (27 サービス)

サービス総数は **27** とする (横断 2 + Dispatch 3 + Delivery 8 + CallerManagement 5 + TemplateManagement 1 + SuppressionAndOptOut 4 + WebhookIngestion 4)。

> **Note (2026-05-09 追記、 ADR-013 連動)**: 本節の 27 サービス棚卸し (caller-dispatch-api / operator-caller-api / 4 dispatcher / 4 webhook 系 API 集約サービス) は **ADR-013 §13-3 で 35 deployable Cloud Run binary に再構成済み** (UC 23 + Sub 10 + 横断 2)。 1 UseCase = 1 Cloud Run binary、 1 Subscriber = 1 Cloud Run binary。 caller-dispatch-api 等の API 集約サービス名は廃止し、 `crier-{bc}-uc-{uc-name}` / `crier-{bc}-sub-{sub-name}` 形式の binary 名に置き換わる。 §9-8 / §9-9 の Mermaid 図中の API 集約サービス参照名は陳腐化、 BC 設計書の「対応サービス」 表更新は ADR-013 §13-7 連動別タスク。

### 横断インフラ層 (2 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `outbox-publisher` | (なし) | Eventarc (Firestore events サブコレクション write) | Firestore に書き込まれた DomainEvent を Pub/Sub `domain-events` に publish。優先度 (`MessageDispatchReceived.priority`) に応じて `dispatch.high` / `dispatch.normal` / `dispatch.low` トピックにも分岐 publish | ADR-001 §6 §7 |
| `audit-log-record-subscriber` | (なし) | Pub/Sub `domain-events` 購読 | 全 DomainEvent を監査ログ永続化先に書き込み | `subscribers/audit-log-record.md` |

### Dispatch BC (3 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `caller-dispatch-api` | Caller | HTTP (PSC + IAM) | POST /dispatches (受領), GET /dispatches/{id} (詳細), GET /dispatches (検索), POST /dispatches/{id}/cancel (キャンセル受領) | UC: `message-dispatch.md` / `get-dispatch.md` / `search-dispatches.md` / `cancel-dispatch.md` |
| `dispatch-validation-expansion-service` | (内部) | Pub/Sub `domain-events` 購読 | `MessageDispatchReceived` を受け、検証 → 展開 (1 Dispatch から N Message を生成) | UC: `validate-dispatch.md` / `expand-dispatch.md` |
| `dispatch-counter-update-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | Message 状態遷移イベントを受け、`MessageDispatch.RecordMessageOutcome` で Dispatch カウンタを更新 | `subscribers/dispatch-counter-update.md` |

### Delivery BC (8 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `operator-message-api` | Operator | HTTP (PSC + IAM) | GET /admin/messages/{id} (詳細), GET /admin/messages (検索) | UC: `get-message.md` / `search-message.md` |
| `email-dispatcher` | (内部) | Pub/Sub `dispatch.{priority}` + チャネルフィルタ | SendGrid Web API 呼出、Message 状態遷移イベント発行 | UC: `send-message.md` / ADR-003 |
| `sms-dispatcher` | (内部) | 同上 (channel=sms) | Plivo Messaging API 呼出 | UC: `send-message.md` / ADR-004 |
| `push-dispatcher` | (内部) | 同上 (channel=push.fcm or push.apns) | FCM / APNs 呼出 | UC: `send-message.md` |
| `thirdparty-dispatcher` | (内部) | 同上 (channel=line or slack) | LINE Messaging API / Slack Web API 呼出 | UC: `send-message.md` |
| `message-enqueue-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `MessageInitialized` / `MessageRetryScheduled` を受け、Suppression / OptOut チェック後に `channel.{channel}` トピックへ enqueue (or Suppressed / OptedOut / Scheduled へ遷移) | `subscribers/message-enqueue.md` / UC: `enqueue-message.md` |
| `message-retry-schedule-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `MessageAttemptRecorded(nextStatus=TransientlyFailed)` を受け、`MessageRetryScheduled` を発行 | `subscribers/message-retry-schedule.md` / UC: `retry-message.md` |
| `message-cascade-cancel-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `MessageDispatchCancelled` を受け、配下 Message を Cancel に遷移させる | `subscribers/message-cascade-cancel.md` |

### CallerManagement BC (5 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `caller-self-api` | Caller | HTTP (PSC + IAM) | POST /callers/self/archive (Caller 本人による archive) | UC: `archive-caller.md` |
| `operator-caller-api` | Operator | HTTP (PSC + IAM) | POST /admin/callers (登録), PATCH /admin/callers/{id} (編集), POST /admin/callers/{id}/archive (Operator override archive), POST /admin/callers/{id}/purge-pii (PII 消去), GET /admin/callers/{id} (詳細), GET /admin/callers (検索) | UC: `register-caller.md` / `edit-caller.md` / `operator-archive-caller.md` / `operator-purge-caller-pii.md` / `get-caller.md` / `search-caller.md` |
| `caller-pii-retention-purge-subscriber` | (内部) | Pub/Sub `domain-events` 購読 + Cloud Scheduler | `CallerArchived` 後 36 ヶ月経過時に PII Tombstone Event を発行 (ADR-008) | `subscribers/caller-pii-retention-purge.md` |
| `caller-webhook-notify-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | Caller 設定済み Webhook URL に POST 通知 | `subscribers/caller-webhook-notify.md` |
| `system-automatic-archive-subscriber` | (内部) | Pub/Sub `domain-events` 購読 (個別 trigger ごとにフィルタ) | ADR-007 §2 の trigger 命名規約に従う自動 archive Subscriber 共通フレームワーク。個別 trigger は別 ADR で起票 | `subscribers/system-automatic-archive.md` / ADR-007 |

### TemplateManagement BC (1 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `caller-template-api` | Caller | HTTP (PSC + IAM) | POST /templates (Draft 作成), POST /templates/{id}/activate (Active 化), GET /templates/{id} (詳細), GET /templates (検索) | UC: `create-template.md` / `activate-template.md` / `get-template.md` |

### SuppressionAndOptOut BC (4 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `operator-suppression-api` | Operator | HTTP (PSC + IAM) | POST /admin/suppression-lists/{id}/purge (Operator による特定エントリの論理削除) | UC: `operator-purge-suppression-entries.md` / ADR-008 |
| `suppression-list-auto-update-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `MessageBounced` (HardBounce 判定) と SpamReport 系イベントを受け、SuppressionList に AddSuppressionEntry | `subscribers/suppression-list-auto-update.md` |
| `suppression-list-archive-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `CallerArchived` を受け、配下 SuppressionList を ArchiveList に遷移 | `subscribers/suppression-list-archive.md` |
| `opt-out-list-archive-subscriber` | (内部) | Pub/Sub `domain-events` 購読 | `CallerArchived` を受け、配下 OptOutList を ArchiveList に遷移 | `subscribers/opt-out-list-archive.md` |

### WebhookIngestion BC (4 サービス)

| サービス名 | 利用者層 | トリガ | 役割 | 関連設計書 |
|---|---|---|---|---|
| `email-webhook-receiver` | ExternalProvider | HTTP (公開、署名検証) | POST /webhooks/email。SendGrid Event Webhook を受信、ECDSA 署名検証後に Pub/Sub `email-webhook-events` へ正規化 publish | ADR-003 |
| `sms-webhook-receiver` | ExternalProvider | HTTP (公開、署名検証) | POST /webhooks/sms。Plivo Status Callback Webhook を受信、HMAC-SHA256 署名検証後に Pub/Sub `sms-webhook-events` へ正規化 publish | ADR-004 |
| `email-webhook-handler-subscriber` | (内部) | Pub/Sub `email-webhook-events` 購読 | Email 系 Message に `MarkAsDelivered` / `MarkAsBounced` / `MarkAsRead` / `MarkAsClicked` を発行。SpamReport は SuppressionList に AddSuppressionEntry を発行 | UC: `handle-provider-webhook.md` (Email 経路) |
| `sms-webhook-handler-subscriber` | (内部) | Pub/Sub `sms-webhook-events` 購読 | SMS 系 Message に状態遷移コマンドを発行 | UC: `handle-provider-webhook.md` (SMS 経路) |

## 9-8. コンポーネント構成図 (Mermaid)

```mermaid
flowchart LR
    subgraph Actors[利用者層]
        Caller[Caller<br/>利用アプリ]
        Operator[Operator<br/>運用者]
        Provider[ExternalProvider<br/>SendGrid/Plivo/FCM/APNs/LINE/Slack]
    end

    subgraph Dispatch[Dispatch BC]
        CDA[caller-dispatch-api]
        DVE[dispatch-validation-<br/>expansion-service]
        DCU[dispatch-counter-<br/>update-subscriber]
    end

    subgraph Delivery[Delivery BC]
        OMA[operator-message-api]
        ED[email-dispatcher]
        SD[sms-dispatcher]
        PD[push-dispatcher]
        TD[thirdparty-dispatcher]
        MES[message-enqueue-<br/>subscriber]
        MRS[message-retry-schedule-<br/>subscriber]
        MCC[message-cascade-cancel-<br/>subscriber]
    end

    subgraph CallerMgmt[CallerManagement BC]
        CSA[caller-self-api]
        OCA[operator-caller-api]
        CPRP[caller-pii-retention-<br/>purge-subscriber]
        CWN[caller-webhook-<br/>notify-subscriber]
        SAA[system-automatic-<br/>archive-subscriber]
    end

    subgraph TemplateMgmt[TemplateManagement BC]
        CTA[caller-template-api]
    end

    subgraph SuppOO[SuppressionAndOptOut BC]
        OSA[operator-suppression-api]
        SLAU[suppression-list-auto-<br/>update-subscriber]
        SLA[suppression-list-<br/>archive-subscriber]
        OOLA[opt-out-list-<br/>archive-subscriber]
    end

    subgraph WebhookIn[WebhookIngestion BC]
        EWR[email-webhook-receiver]
        SWR[sms-webhook-receiver]
        EWH[email-webhook-<br/>handler-subscriber]
        SWH[sms-webhook-<br/>handler-subscriber]
    end

    subgraph Infra[横断インフラ層]
        FS[(Firestore<br/>EventStore + ReadModel)]
        OP[outbox-publisher]
        ALR[audit-log-record-<br/>subscriber]
        PS{{Pub/Sub<br/>domain-events / dispatch.* /<br/>channel.* / *-webhook-events}}
        AL[(監査ログ)]
    end

    Caller -->|HTTPS PSC+IAM| CDA
    Caller -->|HTTPS PSC+IAM| CSA
    Caller -->|HTTPS PSC+IAM| CTA
    Operator -->|HTTPS PSC+IAM| OMA
    Operator -->|HTTPS PSC+IAM| OCA
    Operator -->|HTTPS PSC+IAM| OSA
    Provider -->|HTTPS 公開 + 署名検証| EWR
    Provider -->|HTTPS 公開 + 署名検証| SWR

    CDA --> FS
    CSA --> FS
    OCA --> FS
    CTA --> FS
    OMA -.read.-> FS
    OSA --> FS
    DVE --> FS
    ED --> FS
    SD --> FS
    PD --> FS
    TD --> FS
    MES --> FS
    MRS --> FS
    MCC --> FS
    CPRP --> FS
    CWN -.read.-> FS
    SAA --> FS
    SLAU --> FS
    SLA --> FS
    OOLA --> FS
    EWH --> FS
    SWH --> FS

    FS -->|Eventarc| OP
    OP --> PS
    EWR --> PS
    SWR --> PS

    PS --> DVE
    PS --> DCU
    PS --> ED
    PS --> SD
    PS --> PD
    PS --> TD
    PS --> MES
    PS --> MRS
    PS --> MCC
    PS --> CPRP
    PS --> CWN
    PS --> SAA
    PS --> SLAU
    PS --> SLA
    PS --> OOLA
    PS --> EWH
    PS --> SWH
    PS --> ALR

    ALR --> AL
    CWN -->|HTTPS 通知| Caller
```

## 9-9. イベントフロー図 (送信依頼から配信完了までの主経路)

```mermaid
sequenceDiagram
    autonumber
    actor C as Caller
    participant CDA as caller-dispatch-api
    participant FS as Firestore EventStore
    participant OP as outbox-publisher
    participant PS as Pub/Sub
    participant DVE as dispatch-validation-<br/>expansion-service
    participant MES as message-enqueue-<br/>subscriber
    participant DSP as {channel}-dispatcher
    participant Prov as ExternalProvider
    participant WR as {channel}-webhook-<br/>receiver
    participant WH as {channel}-webhook-<br/>handler-subscriber
    participant DCU as dispatch-counter-<br/>update-subscriber
    participant CWN as caller-webhook-<br/>notify-subscriber
    participant ALR as audit-log-record-<br/>subscriber

    C->>CDA: POST /dispatches
    CDA->>FS: append MessageDispatchReceived
    CDA-->>C: 202 Accepted
    FS->>OP: Eventarc trigger
    OP->>PS: publish domain-events
    PS->>ALR: 全 DomainEvent (並列発火)
    PS->>DVE: MessageDispatchReceived
    DVE->>FS: append MessageDispatchValidating / Expanding
    DVE->>FS: append MessageInitialized × N
    FS->>OP: Eventarc trigger
    OP->>PS: publish (domain-events)
    PS->>MES: MessageInitialized
    MES->>FS: Suppression/OptOut チェック → append MessageEnqueued (or Suppressed/OptedOut/Scheduled)
    FS->>OP: Eventarc trigger
    OP->>PS: publish channel.{channel}
    PS->>DSP: MessageEnqueued
    DSP->>Prov: 外部 API 呼出
    DSP->>FS: append MessageDispatchingStarted / MessageAttemptRecorded
    Prov->>WR: Webhook 通知
    WR->>PS: publish {channel}-webhook-events
    PS->>WH: Webhook event
    WH->>FS: append MessageDelivered / MessageBounced / MessageRead / MessageClicked
    FS->>OP: Eventarc trigger
    OP->>PS: publish domain-events
    PS->>DCU: Message 状態遷移イベント
    DCU->>FS: append MessageDispatch.RecordMessageOutcome
    PS->>CWN: Caller 通知対象イベント
    CWN->>C: HTTPS POST (Caller の WebhookURL)
```

# 影響

## Positive

- BC 境界がコードベース・サービス境界・データストア境界 (Firestore コレクション境界) と一致するため、変更影響範囲がドメイン境界に閉じる。
- 利用者層を完全分離することで Cloud Run IAM (`roles/run.invoker` バインディング) を利用者ごと独立に設定でき、Operator 用 SA を Caller サービスに付与する必要がない。権限漏洩面が最小化される。
- 11 Subscriber が独立スケールするため、購読仕様変更や障害が他 Subscriber に伝播しない。Pub/Sub subscription / フィルタ式は Subscriber ごとに独立管理する。
- ADR-001 §2 の不整合 (Subscriber 5 vs 実際 11) を本 ADR で明示的に上書き解消し、コンプライアンスチェックが Terraform リソースカウントで自動検査可能になる。
- 横断インフラ層を分離したことで Outbox publisher と AuditLogger の責務が「全 BC を観察する」点で明確化され、BC ごとに分散させる場合より subscription 設定が単純化する。
- Mermaid 構成図 / イベントフロー図によりコンポーネント全体の見通しが ADR 上で完結し、新規参加者のオンボーディングコストが下がる。

## Negative

- Cloud Run サービス数が 27 になり、Terraform module / デプロイパイプライン / 監視ダッシュボードの管理工数が増える。個人開発スケールでもサーバレス前提でアイドル時の稼働コストはほぼゼロだが、運用認知負荷は上がる。
- BC × 利用者層の両軸乗積は組合せがゼロのセル (例: Operator が Dispatch を直接書き換える UC、Operator が Template を書き換える UC は現状未定義) も生むため、将来 UC が追加されたとき新サービスを増やす判断が必要になる。
- 11 Subscriber 独立化により Pub/Sub subscription / フィルタ式の数が 11 + Webhook ハンドラ系 4 = 15 以上となり、フィルタ衝突や購読漏れを CI で検出する仕組みが必要になる (本 ADR のコンプライアンス節で対応)。
- Caller archive 本人経路 (`caller-self-api`) と Operator archive (`operator-caller-api`) は同一集約 (Caller) を別サービスから書き換えるため、楽観的ロック (expectedVersion) の競合可能性が増える。EventStore レベルでの衝突検知は ADR-001 §5 で確保済みだが、両サービスのバージョン整合性監視を観測ダッシュボードで可視化する必要がある。
- ADR-001 §2 の Subscriber 記述を本 ADR で部分上書きしたため、ADR-001 単体を読んだ場合の不整合が残る。ADR-001 §2 への脚注追加を §備考のフォローアップタスクで必須化する。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| サービス総数 = 27 | Terraform で Cloud Run リソースを一元管理し、CI で `count(google_cloud_run_v2_service) == 27` を assert | 自動 |
| サービス命名規則 (`{利用者層プレフィックス}-{BC または機能}-{api|service|subscriber|dispatcher|receiver}`) | Terraform リソース名を CI で正規表現検査 | 自動 |
| 6 BC とサービス帰属の一致 | `subscribers/*.md` ファイル名 → §9-7 の Subscriber 名対応を CI で検査。差分があればエラー | 自動 |
| BC 境界とコードリポジトリの一致 | モジュール / パッケージレイアウトを ADR-002 後続 ADR で確定し、import 方向を hlint カスタムルールで検査 | 半自動 (ADR-002 後続 ADR で具体化) |
| 公開 ingress は WebhookIngestion BC のみ | Terraform で Cloud Run ingress 設定を `INGRESS_TRAFFIC_INTERNAL_ONLY` 固定、WebhookIngestion BC 内 (`email-webhook-receiver` / `sms-webhook-receiver`) のみ `INGRESS_TRAFFIC_ALL` を許可。OPA / sentinel ポリシーで他サービスの `ALL` 設定を拒否 | 自動 |
| Caller 用サービスに Operator 用 IAM が付与されない | Terraform `google_cloud_run_service_iam_binding` を BC × 利用者層ごとに分離記述、CI で交差付与 (Caller サービスに Operator SA、Operator サービスに Caller SA) を検査 | 自動 |
| 11 Subscriber が独立 Cloud Run | Subscriber 用 Cloud Run リソースを Terraform module 化し、`subscribers/*.md` ファイル数 == リソース数を CI で assert | 自動 |
| Outbox publisher が唯一の publish 経路 | API / dispatcher / Subscriber コードで Pub/Sub publish クライアントの import を hlint で禁止 (`outbox-publisher` のみ許可) | 自動 |
| ADR-001 §2 の上書き整合性 | ADR-001 §2 の「Subscriber 5 種」記述に本 ADR-009 への参照脚注を追加するフォローアップタスクを §備考で必須化、PR レビューで確認 | 手動 |
| Webhook 受信は署名検証必須 | `email-webhook-receiver` / `sms-webhook-receiver` のコード上で署名検証関数の呼出を強制する hlint ルールおよびテストを設置 | 半自動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日: 未確定 (ステータス: 提案済み)
- 承認者: 未確定
- 最終更新日: 2026-05-09
- 変更点: 初版作成
- 2026-05-09: ADR-011 §11-7 連動でシーケンス図の MessageQueued を MessageEnqueued に修正
- 2026-05-09: ADR-009/010/011/012 連動で §後続 ADR に解決済み項目を追記 (ステータス supersede なし)
- 2026-05-09: ADR-013 連動で §9-4 / §9-7 を上書き (Subscriber 11 deployable は維持しつつ「BC main cabal package 内 executable stanza」 化、 27 サービス棚卸し → 35 deployable Cloud Run binary)。 §9-8 / §9-9 の Mermaid 図中 API 集約サービス名 (caller-dispatch-api 等) は陳腐化、 BC 設計書修正は ADR-013 §13-7 連動別タスク。 ステータス supersede なし。

## フォローアップタスク

1. **ADR-001 §2 への脚注追加**: 「Subscriber は ADR-009 §9-6 で 11 種に上書き決定済み。サービス棚卸しは ADR-009 §9-7 を参照」と追記する。ADR-001 のステータスは「承認済み」を維持し supersede はしない。
2. **CLAUDE.md の Repository Status 更新**: ADR-009 確定によりサービス分割が完成した旨を 1 文追記する。実装層は依然未着手のため Repository Status の他記述は維持する。
3. **UC × サービスマトリクスの生成**: 23 UC × 27 サービスの対応表を `docs/reviews/uc-service-matrix.md` に作成する (実装フェーズ前に実施)。

## 後続 ADR で扱う項目 (本 ADR の対象外)

- モジュール / ディレクトリ構成 (Haskell パッケージレイアウト、リポジトリ単一 / 複数の判断)
- 観測性ポリシー / SLI / SLO (27 サービス共通)
- `system-automatic-archive` 個別 trigger の仕様 (ADR-007 §4 のプロセスで個別 ADR を起票)
- Operator 認証フロー (人間 IAM vs 専用 SA、Workforce Identity Federation 検討)
- 長期予約配信代替手段 (Pub/Sub ackDeadline 上限超過対応)
- Terraform module の骨格設計 (27 サービス分の Cloud Run / IAM / Pub/Sub / Eventarc 共通化)

**解決済み (2026-05-09 追記)**:
- 観測性ポリシー / SLI / SLO (27 サービス共通) の実装手段 → ADR-010 §10-6 で部分解決 (サイドカーパターンによる OpenTelemetry Collector + Cloud Profiler agent)。SLI / SLO の数値設計は引き続き別 ADR で扱う。
- §9-9 シーケンス図の MessageQueued 表記 → ADR-011 §11-7 連動で MessageEnqueued に修正済み (本 ADR §備考の変更点欄を参照)。
- BC ごと domain library の独立 / Shared Kernel / ACL 配置ルール → ADR-010 §10-2-§10-5 で確定。Subscriber 共通インターフェース / Schedule / ProviderMessageIdentifier / Template events 拡張は ADR-011 で確定。MessageDispatchExpanded payload 軽量化と Caller rename は ADR-012 で確定。
- §9-7 の 27 サービス棚卸し / API 集約サービス分割 → ADR-013 §13-3 で 35 deployable Cloud Run binary (UC 23 + Sub 10 + 横断 2) に再構成。 1 UseCase = 1 Cloud Run binary、 1 Subscriber = 1 Cloud Run binary。
- §後続「モジュール / ディレクトリ構成 (Haskell パッケージレイアウト、 リポジトリ単一 / 複数の判断)」 → ADR-010 で monorepo + Cabal multi-package + BC × 4 layer 分割が確定 → ADR-013 §13-1 で BC = 1 cabal package + 7 layer subdirectory + multi-exe stanza に再上書き (cabal package 数 52 → 53 → 10)。
- §後続「Terraform module の骨格設計 (27 サービス分の Cloud Run / IAM / Pub/Sub / Eventarc 共通化)」 → ADR-013 §13-3 で 35 deployable binary に拡大したため、 Terraform module 設計は 35 binary 前提で別タスク。
