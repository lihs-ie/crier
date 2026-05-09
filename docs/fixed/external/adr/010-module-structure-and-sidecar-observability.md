# タイトル
ADR-010: モジュール構成・BC ごとモデル独立・サイドカー観測性

monorepo + Cabal multi-package で 6 Bounded Context ごとに独立ドメインを持ち、Shared Kernel を中粒度 (識別子 + Instant/Timeline + Channel + ValidationError + I18nMap/Language/Timezone) で切り出す。BC 跨ぎイベント購読は送信 BC が events を Published Language として公開し、受信 BC 内 ACL で翻訳する。観測性は Cloud Run multi-container の sidecar に OpenTelemetry Collector + Cloud Profiler agent を載せて 4 種の責務 (メトリクス / 分散トレース / 構造化ログ / プロファイリング) を集約し、ADR-002 §6 の「katip → stdout → Cloud Logging 自動収集」記述を本 ADR で部分上書きする。

# ステータス
提案済み

# コンテキスト

ADR-009 で 27 サービスへのサービス分解を確定し、ADR-002 で Haskell + Cabal + Servant + katip の技術スタックを確定したが、以下の実装層の構造判断が未確定である。

1. **ディレクトリ / モジュール構成**: monorepo / polyrepo の選択、Cabal package の切り方、サービスとドメイン library の分離方針。ADR-002 §10 (Terraform module 構造の対象外宣言) および ADR-009 §後続 ADR で「対象外」と明示済み。
2. **BC ごとのドメインモデル独立化**: `docs/fixed/internal/domains/` 配下は CLAUDE.md「ドメインモデル設計書の記述ルール」に従い実装非依存の論理モデルとして単一定義されているが、ADR-009 で確定した 6 BC それぞれが独自のドメイン表現を持つ (例: `Caller` が CallerManagement では PII / Webhook / archive 状態を含むフル集約、Dispatch では `CallerIdentifier` + Active 状態フラグだけ) 形にするかが未確定。
3. **Shared Kernel の境界**: `domains/common.md` には 9 種の共通概念 (Instant / Timeline / ValidationError / RejectionReason / CancellationReason / PurgeReason / Language / I18nMap / Timezone) が定義されているが、どこまで全 BC で共有し、どこから BC 独自定義にするかが未確定。
4. **ACL (Anti-Corruption Layer) 配置ルール**: BC 跨ぎイベント購読 (`dispatch-counter-update-subscriber` は Delivery BC の Message イベントを購読、`suppression-list-auto-update-subscriber` は Delivery BC の MessageBounced を購読、`audit-log-record-subscriber` は全 BC のイベントを購読、`message-cascade-cancel-subscriber` は Dispatch BC の MessageDispatchCancelled を購読、`suppression-list-archive-subscriber` / `opt-out-list-archive-subscriber` は CallerManagement BC の CallerArchived を購読、`caller-webhook-notify-subscriber` は複数 BC の通知対象イベントを購読) において、送信側 BC の DomainEvent 型を受信側 BC がどう扱うかのルールが未確定。
5. **観測性の実装手段**: ADR-001 §後続 / ADR-002 §後続 / ADR-009 §後続でいずれも「観測性ポリシーは別 ADR で扱う」と先送りされている。ADR-002 §6 では `katip` で構造化 JSON ログを stdout に書き、Cloud Run の自動収集経由で Cloud Logging の jsonPayload に流す方式が決定済みだが、メトリクス / 分散トレース / プロファイリングの実装手段は未確定。

主な検討対象と考慮した代替案:

1. **リポジトリ戦略**: monorepo + Cabal multi-package / polyrepo / monorepo + Stack。polyrepo は共通ドメインの同期コストが 27 リポジトリに伝播する。Stack は ADR-002 §2 で Cabal が確定済みのため対象外。
2. **BC ごとモデル独立**: 完全独立 / Shared Kernel に全モデル集約 / 一部集約のみ独立。Shared Kernel への集約は BC 境界の意味を喪失させる。部分独立は集約ごとに方針が異なり混乱を生む。
3. **Shared Kernel 範囲**: 狭 (識別子のみ) / 中 / 広 (common.md 全体)。広い Kernel は `RejectionReason` のような BC 文脈依存型まで共有してしまう。狭い Kernel は `Channel` / `Instant` / `ValidationError` といった真に共通の基盤型まで BC ごと再定義させてしまう。
4. **ACL 配置**: 受信 BC 内のみ ACL / 送信 BC events 公開 + 受信 BC ACL / cross-cutting に events 集約。受信 BC のみの ACL は送信側で型統制ができず JSON スキーマ Drift が起きる。cross-cutting に events を集約すると BC 独立性が弱まる。
5. **サイドカー責務**: メトリクスのみ / メトリクス+トレース / 4 種 (メトリクス + トレース + ログ + プロファイリング) すべて / サイドカー不採用で Cloud Run 標準のみ。サイドカー不採用は Cloud Run 標準の stdout ログと自動メトリクスに依存する形で、トレース sampling とプロファイリングが弱い。

# 決定

## 10-1. monorepo + Cabal multi-package を採用する

リポジトリは 1 つ。リポジトリルートに `cabal.project` を置き、`packages/` 配下に複数の cabal package を並べる。各 package は `package.cabal` を持ち、`cabal.project.freeze` で依存版を pin する。これは ADR-002 §2 の Cabal 採用を踏襲した実装層の構造決定である。

理由: ドメイン (`docs/fixed/internal/domains/`) と UC (`docs/fixed/internal/use-cases/`) が単一リポジトリに集約されているため、ドメイン論理モデルとコード実装の同期は monorepo が最も低コスト。polyrepo は 27 リポジトリ間で共通変更を伝播させる必要があり、ドメインモデル変更時の手間が許容範囲を超える。

## 10-2. BC ごとに独立したドメインモデル library を持つ

6 BC それぞれに `packages/{bc}/domain/` (cabal package `crier-{bc}-domain`) を置き、その BC が必要とする集約・値オブジェクト・Decider・Repository port を独自定義する。同じ概念であっても BC ごとに異なる型として定義する。

具体例:

- `Caller` 概念
  - `crier-caller-management-domain` の `Caller` = フル集約 (`identifier` / `state` / `serviceAccountEmail` / `webhookConfiguration` / `suspension` / `revocation` / `archival` / Decider)
  - `crier-dispatch-domain` の `CallerSnapshot` = `CallerIdentifier` + Active 状態フラグ + `WebhookSigningSecret` ハッシュのみ (送信権限判定に必要な最小情報)
  - `crier-delivery-domain` の `CallerSnapshot` = `CallerIdentifier` + 通知発信用 `WebhookURL` のみ
  - `crier-suppression-and-opt-out-domain` の `CallerSnapshot` = `CallerIdentifier` のみ (List 所有者の参照)

`docs/fixed/internal/domains/` の論理モデルは BC 横断の参照仕様であり、各 BC が論理モデルから抜き出すサブセットを実装することを認める。論理モデル更新時は影響を受ける BC の domain library 全てを同 PR で更新することを §コンプライアンスで規定する。

> **Note (2026-05-09 追記、 ADR-013 連動)**: 「BC ごとモデル独立」 の方針は **維持** (Caller の PII / Webhook / archive 状態を CallerManagement BC のみが扱い、 Dispatch BC は CallerSnapshot のみを扱う等の論理的分離は不変)。 ただし cabal 表現は ADR-013 §13-1 で「BC × 4 lib package (`crier-{bc}-{domain,events,acl,infra}`)」 → 「BC × 1 lib package (`crier-{bc}`) + 7 layer subdirectory (`src/Crier/{BC}/{Domain,UseCase,Subscriber,Events,ACL,Infrastructure,Capabilities}/`) + multi-exe stanza」 に上書き済み。 cabal package 数 52 → 53 → 10。 layer 違反検査は cabal `build-depends` から hlint custom rule に移行。

## 10-3. Shared Kernel を `packages/cross-cutting/kernel/` に集約する (中粒度)

以下の 6 種を Shared Kernel として cabal package `crier-kernel` に置く。

- 識別子の生成基底 (ULID 取扱い、`Identifier` 型クラス、`XXXIdentifier` の 1 文字 newtype 化)
- `Instant` / `Timeline` (`domains/common.md` §タイムスタンプ・タイムライン)
- `Channel` enum (`Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack`)
- `ValidationError` 共通型 (`domains/common.md` §検証エラー、9 variant)
- `I18nMap` / `Language` / `Timezone` (`domains/common.md` §言語コード・言語マップ・タイムゾーン)
- 上記の hspec / QuickCheck の generator + arbitrary 定義 (test ヘルパ)

以下の 3 種は Shared Kernel に **入れない** (BC ごと独自定義) :

- `RejectionReason` (Dispatch BC で `CallerInactive` / `TemplateNotActive` 等を持つが、SuppressionAndOptOut BC では別 variant 集合を持ちうる)
- `CancellationReason` (`RequestedByCaller` / `OperatorOverride` / `SystemAbort` の variant は Dispatch BC のキャンセル文脈に固有)
- `PurgeReason` (`OperatorOverride` / `AutomaticByRetention` の variant は CallerManagement BC の PII 消去文脈に固有、ADR-008 で確定済み)

各集約の状態 enum (`MessageState` / `MessageDispatchState` / `CallerState` / `TemplateState` / `SuppressionListStatePhase` / `OptOutListStatePhase`) と各集約のコマンド・イベント型は Shared Kernel に入れず、§10-2 の `crier-{bc}-domain` および §10-4 の `crier-{bc}-events` に振る。

> **Note (2026-05-09 追記)**: 本節の Shared Kernel 範囲は維持しつつ、ADR-011 §11-2 で横断インフラ層に新規 cabal package `crier-subscriber-base` (`packages/cross-cutting/subscriber-base/`) を追加。Shared Kernel ではなく cross-cutting infra として位置付け。これに伴い ADR-010 §10-5 の cabal package 数 52 → 53 に増加。

## 10-4. ACL 配置: 送信 BC が events を Published Language として公開 + 受信 BC 内 ACL で翻訳

各 BC は `packages/{bc}/events/` (cabal package `crier-{bc}-events`) を独立 sub-package として提供する。本 sub-package には DomainEvent 型と JSON envelope (Pub/Sub payload schema、Aeson の `ToJSON` / `FromJSON` 実装) のみを含む。

他 BC が import してよいのは `crier-{bc}-events` のみで、`crier-{bc}-domain` (内部 domain library) は他 BC から import 禁止とする。受信側 BC は `packages/{bc}/acl/` (cabal package `crier-{bc}-acl`) に Anti-Corruption Layer モジュールを置き、受信した他 BC events を BC 内モデルへ翻訳するロジックをここに集約する。

BC 境界を跨ぐ場合の依存方向は `送信BC.events ← 受信BC.acl ← 受信BC.domain` の一方向に固定する。送信側が events スキーマを変更した際の互換性破壊は受信側 ACL のテストで検出する。

> **Note (2026-05-09 追記)**: ADR-011 §11-3 で Schedule の所在を「Dispatch BC 一次定義 + events 経由で Delivery に伝播」、ADR-011 §11-4 で ProviderMessageIdentifier の所在を「Delivery / WebhookIngestion BC 別表現 + ACL 翻訳」と確定。ADR-012 §12-1 で MessageDispatchExpanded payload を `messageIdentifiers` のみに軽量化 (Pub/Sub 10 MiB size 上限対応)。

> **Note (2026-05-09 追記、 ADR-013 連動)**: events 配置は ADR-013 §13-2 で「独立 cabal lib (`crier-{bc}-events`)」 → 「BC main lib 内 `Crier.{BC}.Events.*` module として同居」 に上書き済み。 「Published Language として events を Cross-BC 唯一の参照経路にする」 方針は **維持** (実装手段が cabal `build-depends` から hlint custom rule に変わる)。 受信側 BC の ACL は `Crier.{BC}.ACL.*` module として BC main lib 内に集約され、 他 BC の `Crier.{BC'}.Events.*` のみを import 可能 (それ以外の他 BC module への import は hlint で禁止)。

## 10-5. パッケージレイアウトと依存方向ルール

物理ディレクトリ:

```
crier/                                       リポジトリルート
├── cabal.project                            全 package 集約
├── cabal.project.freeze                     依存 pin
├── packages/
│   ├── cross-cutting/
│   │   ├── kernel/                          crier-kernel (§10-3)
│   │   ├── outbox-publisher/                crier-outbox-publisher (executable)
│   │   └── audit-log-record-subscriber/     crier-audit-log-record-subscriber (executable)
│   ├── dispatch/
│   │   ├── domain/                          crier-dispatch-domain
│   │   ├── events/                          crier-dispatch-events (Published Language)
│   │   ├── acl/                             crier-dispatch-acl
│   │   ├── infra/                           crier-dispatch-infra
│   │   ├── caller-dispatch-api/             crier-caller-dispatch-api
│   │   ├── dispatch-validation-expansion-service/
│   │   └── dispatch-counter-update-subscriber/
│   ├── delivery/
│   │   ├── domain/  events/  acl/  infra/
│   │   ├── operator-message-api/
│   │   ├── email-dispatcher/
│   │   ├── sms-dispatcher/
│   │   ├── push-dispatcher/
│   │   ├── thirdparty-dispatcher/
│   │   ├── message-enqueue-subscriber/
│   │   ├── message-retry-schedule-subscriber/
│   │   └── message-cascade-cancel-subscriber/
│   ├── caller-management/
│   │   ├── domain/  events/  acl/  infra/
│   │   ├── caller-self-api/
│   │   ├── operator-caller-api/
│   │   ├── caller-pii-retention-purge-subscriber/
│   │   ├── caller-webhook-notify-subscriber/
│   │   └── system-automatic-archive-subscriber/
│   ├── template-management/
│   │   ├── domain/  events/  acl/  infra/
│   │   └── caller-template-api/
│   ├── suppression-and-opt-out/
│   │   ├── domain/  events/  acl/  infra/
│   │   ├── operator-suppression-api/
│   │   ├── suppression-list-auto-update-subscriber/
│   │   ├── suppression-list-archive-subscriber/
│   │   └── opt-out-list-archive-subscriber/
│   └── webhook-ingestion/
│       ├── domain/                          (集約なし、translation 用 VO のみ)
│       ├── events/                          (内部正規化 events)
│       ├── acl/                             (外部プロバイダ payload → 内部 events)
│       ├── infra/
│       ├── email-webhook-receiver/
│       ├── sms-webhook-receiver/
│       ├── email-webhook-handler-subscriber/
│       └── sms-webhook-handler-subscriber/
├── infra/terraform/
│   ├── modules/
│   │   ├── cloud-run-service/               共通 Cloud Run module (sidecar 設定込み)
│   │   ├── pubsub-topic/
│   │   └── otel-collector-config/
│   └── envs/{dev|staging|prod}/
└── docs/                                    既存 (variants なし)
```

cabal package 数:

| 区分 | 数 |
|---|---|
| `crier-kernel` | 1 |
| 横断 executable (`outbox-publisher` / `audit-log-record-subscriber`) | 2 |
| BC ごと library (`{bc}` × {`domain`, `events`, `acl`, `infra`}) | 6 × 4 = 24 |
| BC ごと executable (ADR-009 §9-7 の 27 サービスから横断 2 を除く) | 25 |
| **合計** | **52** |

依存方向ルール (cabal の `build-depends` で表現、CI で検査):

| package 種別 | 依存可能 | 依存禁止 |
|---|---|---|
| `crier-kernel` | (なし) | 全 package |
| `crier-{bc}-events` | `crier-kernel` のみ | 自 BC の domain/acl/infra、他 BC の全 package |
| `crier-{bc}-domain` | `crier-kernel`、自 BC の `crier-{bc}-events` | 自 BC の acl/infra、他 BC の全 package |
| `crier-{bc}-acl` | `crier-kernel`、自 BC の `crier-{bc}-domain`、他 BC の `crier-{bc'}-events` (events のみ) | 他 BC の domain/acl/infra |
| `crier-{bc}-infra` | `crier-kernel`、自 BC の `crier-{bc}-domain`、自 BC の `crier-{bc}-acl` | 他 BC の全 package |
| `crier-{service-name}` (BC 内 executable) | `crier-kernel`、自 BC の domain/events/acl/infra | 他 BC の全 package |
| `crier-outbox-publisher`、`crier-audit-log-record-subscriber` (横断 executable) | `crier-kernel`、全 BC の `crier-{bc}-events` | 他 BC の domain/acl/infra |

> **Note (2026-05-09 追記)**: 本節の依存方向ルール表に対し、ADR-011 §11-1 で Subscriber が他 BC events を購読して自 BC EventStore に append する経路を実装明確化 (ケース A: Dispatch BC が Delivery EventStore に直接 append しない、ケース B: WebhookIngestion handler が SuppressionList へ直接コマンド発行しない)。ADR-011 §11-2 で `crier-subscriber-base` を追加 (cabal package 数 52 → 53)。

> **Note (2026-05-09 追記、 ADR-013 連動)**: 本節の物理ディレクトリ構成 (BC × `domain/events/acl/infra/{service-name}` 5 種ディレクトリ) と依存方向ルール表 (BC × 4 layer cabal package) は、 ADR-013 §13-1 / §13-4 で「BC = 1 cabal package + multi-exe stanza、 src/Crier/{BC}/* module 階層 + hlint custom rule で layer 強制」 に上書き済み。 cabal package 数 52 → 53 → **10** (横断 4 + BC main 6)。 deployable Cloud Run binary 数は 27 → **35** (横断 exe 2 + UC stanza 23 + Sub stanza 10、 ADR-013 §13-3)。 「BC 境界がコードベースで強制される」 「他 BC の domain/acl/infra に依存しない」 等の方針は **維持** (検査手段が cabal `build-depends` から hlint custom rule に移行)。

## 10-6. サイドカーパターンによる観測性集約

全 27 サービスを Cloud Run multi-container 機能でデプロイし、各サービスにアプリ本体コンテナ + サイドカーコンテナを併走させる。サイドカーは以下 2 つで構成する。

### otel-collector

OpenTelemetry Collector contrib イメージを使用する。

- 受信: アプリから OTLP gRPC (`localhost:4317`) および OTLP HTTP (`localhost:4318`) でメトリクス / 分散トレース / 構造化ログを受信する
- export 先:
  - メトリクス → Cloud Monitoring (Google Cloud Managed Service for Prometheus 経由)
  - 分散トレース → Cloud Trace
  - 構造化ログ → Cloud Logging (jsonPayload 形式を維持)
- sampling: 分散トレースは tail-based sampling (エラーパス 100% / 成功パス 1%) を Collector pipeline で実装する
- pipeline 設定: Terraform module `otel-collector-config` で全 27 サービス共通の Collector 設定 YAML を一元管理し、各サービスの Cloud Run 起動時に Secret / ConfigMap 相当として注入する

### cloud-profiler-agent

Cloud Profiler 公式 agent イメージを使用し、CPU / Heap プロファイルを定期収集して Cloud Profiler に送信する。Haskell エコシステムでの Cloud Profiler 直接対応は未確認のため、agent 経由で OS レベル (CPU) のプロファイリングを優先し、ヒーププロファイリングの可否は別 ADR (ADR-011 候補) で確定する。

### アプリ本体の責務分離

アプリ本体 (Haskell + Servant + katip) は OTLP exporter のみを抱え、Cloud Logging / Cloud Trace / Cloud Monitoring / Cloud Profiler の SDK には直接依存しない。katip の構造化ログは scribe を `crier-kernel` 提供の OTLP scribe に切り替え、stdout ではなく `localhost:4317` の OTel Collector へ送信する。OTLP エンドポイントは環境変数 `OTEL_EXPORTER_OTLP_ENDPOINT` で注入し、ローカル開発時は同変数を localhost 上の Collector または mock に向ける。

### Cloud Run multi-container 設定

Terraform `google_cloud_run_v2_service.template.containers` を 3 コンテナ構成 (app + otel-collector + cloud-profiler-agent) で標準化する。共通 Cloud Run module (`infra/terraform/modules/cloud-run-service/`) で以下を定義する。

- container 数 = 3
- app コンテナの `depends_on` で otel-collector を先に起動
- service account は app と sidecar で同一 (sidecar も Cloud Trace / Cloud Monitoring / Cloud Profiler への書き込み権限を持つ)
- sidecar 用 CPU / memory 標準割当は別 ADR で確定 (本 ADR の対象外)

## 10-7. ADR-002 §6 を本 ADR で部分上書きする

ADR-002 §6 で確定した「katip による構造化ログを stdout に書き、Cloud Run の自動収集経由で Cloud Logging に流す」記述は、本 ADR-010 §10-6 の「katip による構造化ログを OTLP logs として OTel Collector sidecar に送信し、Collector が Cloud Logging に export する」方針に部分上書きする。

ADR-002 §6 の以下の記述は本 ADR で **維持** する。

- katip の採用 (構造化ログライブラリとして)
- hspec / hlint / fourmolu の採用
- Cloud Logging の jsonPayload 形式整合 (OTLP logs を Collector が jsonPayload に変換)

ADR-002 のステータスは「提案済み」を維持し supersede しない。本 ADR §備考のフォローアップタスクで ADR-002 §6 への脚注追加を必須化する。

## 10-8. パッケージ依存方向図 (Mermaid)

```mermaid
flowchart TB
    K[crier-kernel<br/>Shared Kernel]

    subgraph Dispatch[Dispatch BC]
        DE[crier-dispatch-events]
        DD[crier-dispatch-domain]
        DA[crier-dispatch-acl]
        DI[crier-dispatch-infra]
        DX[executables × 3]
    end

    subgraph Delivery[Delivery BC]
        LE[crier-delivery-events]
        LD[crier-delivery-domain]
        LA[crier-delivery-acl]
        LI[crier-delivery-infra]
        LX[executables × 8]
    end

    subgraph CallerMgmt[CallerManagement BC]
        CE[crier-caller-management-events]
        CD[crier-caller-management-domain]
        CA[crier-caller-management-acl]
        CI[crier-caller-management-infra]
        CX[executables × 5]
    end

    subgraph TemplateMgmt[TemplateManagement BC]
        TE[crier-template-management-events]
        TD[crier-template-management-domain]
        TA[crier-template-management-acl]
        TI[crier-template-management-infra]
        TX[executables × 1]
    end

    subgraph SuppOO[SuppressionAndOptOut BC]
        SE[crier-suppression-and-opt-out-events]
        SD[crier-suppression-and-opt-out-domain]
        SA[crier-suppression-and-opt-out-acl]
        SI[crier-suppression-and-opt-out-infra]
        SX[executables × 4]
    end

    subgraph WebhookIn[WebhookIngestion BC]
        WE[crier-webhook-ingestion-events]
        WD[crier-webhook-ingestion-domain]
        WA[crier-webhook-ingestion-acl]
        WI[crier-webhook-ingestion-infra]
        WX[executables × 4]
    end

    subgraph Cross[横断]
        OP[crier-outbox-publisher]
        ALR[crier-audit-log-record-subscriber]
    end

    K --> DE & DD & DA & DI & DX
    K --> LE & LD & LA & LI & LX
    K --> CE & CD & CA & CI & CX
    K --> TE & TD & TA & TI & TX
    K --> SE & SD & SA & SI & SX
    K --> WE & WD & WA & WI & WX
    K --> OP & ALR

    DE --> DD
    DD --> DI
    DI --> DX

    LE --> LD
    LD --> LI
    LI --> LX

    LE -.acl import.-> DA
    DE -.acl import.-> LA

    CE -.acl import.-> SA
    LE -.acl import.-> SA
    LE -.acl import.-> CA
    DE -.acl import.-> CA

    DE & LE & CE & TE & SE & WE -.events only.-> OP
    DE & LE & CE & TE & SE & WE -.events only.-> ALR
```

## 10-9. サイドカー構成図 (Mermaid)

```mermaid
flowchart LR
    subgraph CR[Cloud Run service<br/>例: caller-dispatch-api]
        APP[app container<br/>Haskell + Servant + katip]
        OC[otel-collector<br/>OpenTelemetry Collector]
        CPA[cloud-profiler-agent]
    end

    APP -->|OTLP gRPC<br/>localhost:4317| OC
    APP -.profiling.-> CPA

    OC -->|Managed Prometheus| CM[(Cloud Monitoring)]
    OC -->|OTLP| CT[(Cloud Trace)]
    OC -->|jsonPayload| CL[(Cloud Logging)]
    CPA --> CP[(Cloud Profiler)]

    SA[Service Account]
    SA -.IAM.-> CR
```

# 影響

## Positive

- BC 境界がコードベースで強制でき、変更影響範囲が BC 内に閉じる。違反は cabal `build-depends` の静的解析と hlint カスタムルールで機械検査できる。
- BC ごとモデル独立により、CallerManagement BC が Caller の PII を扱う一方、Dispatch BC は最小限の認可情報しか参照しないため、PII 漏洩面が縮小する。
- ACL を `{bc}/acl/` に集約することで、外部 BC の DomainEvent スキーマ変更時に翻訳ロジックの修正範囲が ACL モジュールに局所化する。
- Shared Kernel を中粒度で切ることで、`Channel` / `Instant` のような真に共通の基盤型は重複定義を避け、`RejectionReason` のような BC 文脈依存型は BC ごと独自定義する形で BC 独立性と DRY のバランスが取れる。
- サイドカーで観測責務を集約することで、アプリ本体は GCP / Cloud Logging / Cloud Trace / Cloud Monitoring / Cloud Profiler の SDK 直接依存をすべて排除でき、ローカル開発時は sidecar を OTel Collector に置換するだけでバックエンドを切替可能になる。
- メトリクス / トレース / ログ / プロファイリングを 1 つの sidecar (OTel Collector) で扱うことで、export 先 (将来的に Datadog / Honeycomb 等への切替) を Collector pipeline 設定だけで変更でき、アプリコード変更が不要。
- Cloud Run multi-container は GA 済みで、Terraform `google_cloud_run_v2_service` の `containers` ブロックで複数コンテナ定義が標準対応している。

## Negative

- Cabal package 数が 52 (kernel 1 + 横断 2 + BC × 4 = 24 + 25 executable) に達し、cabal solver の依存解決時間が増加する。`cabal.project.freeze` で pin することで CI 時間は許容範囲に抑える必要がある。
- BC ごとモデル独立により、`docs/fixed/internal/domains/caller.md` のような論理モデル更新時に複数 BC の domain library を同 PR で更新する手間が発生する。これは PR レビューで両 BC 同時更新を必須化することで運用面で吸収する。
- サイドカー方式は Cloud Run のメモリ配分を sidecar とアプリで分け合うため、アプリ本体が使えるメモリが減少する。各サービスの Cloud Run リソース定義 (CPU / memory) で sidecar 用に明示的にリソース確保が必要となるが、具体的な配分は別 ADR で確定する。
- ADR-002 §6 の「katip stdout → Cloud Logging 自動収集」を本 ADR §10-7 で部分上書きしたため、ADR-002 単体を読むと不整合が残る。本 ADR §備考のフォローアップタスクで ADR-002 §6 への脚注追加を必須化する。
- OTel Collector sidecar の起動失敗時にアプリ本体は健全でも観測データ全種が欠落する。Collector 自体の死活監視 (Cloud Monitoring uptime check の sidecar 内 `:13133/healthcheck` 等) を別途設計する必要がある。
- Haskell エコシステムでの OpenTelemetry SDK / OTLP exporter 対応は Java / Go / Node に比べて成熟度が低く、本 ADR では「OTLP exporter ライブラリの具体選定は別 ADR で確定」と先送りすることで、選定リスクを ADR-011 候補に切り出す。
- `crier-{bc}-events` を Published Language として固定するため、events スキーマ変更時の互換性破壊は受信側全 BC の ACL に伝播する。互換性方針 (Aeson の `omitNothingFields`、optional フィールド追加可、必須フィールド削除不可、enum variant 追加可) は別 ADR または本 ADR §後続項目で確定する。

# コンプライアンス

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| Cabal package 数 = 52 (kernel 1 + 横断 2 + BC × 4 = 24 + executable 25) | CI で `cabal.project` の `packages:` 列挙数を assert | 自動 |
| BC 境界とコード依存方向の一致 (§10-5 の表) | 各 package の `build-depends` を CI でパースし、§10-5 の依存方向ルール表に違反する依存を検査 | 自動 (cabal メタ情報 + カスタムスクリプト) |
| Shared Kernel に集約・コマンド・イベント型を入れない | `crier-kernel/src/` を hlint で検査し、`*Aggregate` / `*Command` / `*Event` 接尾辞のシンボル定義を禁止 | 自動 |
| 他 BC の `crier-{bc}-domain` を import しない | `crier-{bc}-acl` および executable から `crier-{bc'}-domain` への import を hlint で禁止 | 自動 |
| Cloud Run multi-container で sidecar が必ず起動 | Terraform で `google_cloud_run_v2_service.template.containers` の数 = 3 を CI で assert | 自動 |
| アプリは GCP SDK / Cloud Logging API を直接呼ばない | アプリ executable の `build-depends` に `gogol-*` / `google-cloud-haskell-*` / Cloud Logging クライアントを含めないことを CI で検査 | 自動 |
| OTel Collector の export 先設定 | Terraform module `otel-collector-config` で export 先を一元管理し、Cloud Monitoring / Cloud Trace / Cloud Logging 以外への export を OPA / sentinel で禁止 | 自動 |
| ADR-002 §6 上書きの整合性 | ADR-002 §6 の katip 記述に「ログ送信経路は ADR-010 §10-7 で OTLP via OTel Collector sidecar に変更」と脚注追加するフォローアップタスクを §備考に必須化、PR レビューで確認 | 手動 |
| 論理モデル更新時の複数 BC domain library 同時更新 | `docs/fixed/internal/domains/*.md` 変更を含む PR では、影響を受ける `packages/{bc}/domain/` ディレクトリの変更も同 PR に含むことを CI で検査 | 半自動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日: 未確定 (ステータス: 提案済み)
- 承認者: 未確定
- 最終更新日: 2026-05-09
- 変更点: 初版作成
- 2026-05-09: ADR-009/010/011/012 連動で §10-3 / §10-4 / §10-5 に脚注追加 (ステータス supersede なし)
- 2026-05-09: ADR-013 連動で §10-2 / §10-4 / §10-5 を上書き (BC = 1 cabal package + 7 layer subdirectory + multi-exe stanza、 events を BC main lib 内 module 化、 layer 違反検査を hlint custom rule に移行、 cabal package 数 52 → 53 → 10、 deployable Cloud Run binary 数 27 → 35)。 ステータス supersede なし。

## フォローアップタスク

1. **ADR-002 §6 への脚注追加**: 「ログ送信経路は ADR-010 §10-7 で stdout 直接収集から OTLP via OTel Collector sidecar に変更」と追記する。ADR-002 のステータスは「提案済み」を維持し supersede しない。
2. **ADR-009 §後続 ADR への脚注追加**: 「観測性ポリシー / SLI / SLO (27 サービス共通)」のうち実装手段は ADR-010 §10-6 で部分解決済みである旨を ADR-009 §後続 ADR に追記する。SLI / SLO 数値設計は引き続き別 ADR で扱う。
3. **CLAUDE.md の Repository Status 更新**: ADR-010 確定によりディレクトリ構成が確定した旨を 1 文追記する。実装層は依然未着手のため Repository Status の他記述は維持する。

## 後続 ADR で扱う項目 (本 ADR の対象外)

- Haskell OpenTelemetry SDK / OTLP exporter ライブラリ選定 (`hs-opentelemetry-*` 系 / 自前実装の判断、ADR-011 候補)
- 観測性 SLI / SLO 数値設計 (27 サービス共通の SLO、エラー率閾値、レイテンシ目標)
- Cloud Trace の sampling 詳細 (本 ADR §10-6 で tail-based sampling の方針のみ確定、係数や条件は別 ADR)
- Sentry / Datadog / Honeycomb 等の外部 SaaS 利用判断 (ADR-002 §後続項目を継承)
- BC ごと domain library の test 戦略 (hspec / QuickCheck / property-based testing の使い分け)
- Cloud Run multi-container のリソース割当 (sidecar 用 CPU / memory の標準値)
- `crier-{bc}-events` の互換性方針 (optional フィールド追加可、必須フィールド削除不可、enum variant 追加可、JSON envelope バージョニング)
- Haskell における Cloud Profiler 対応 (ヒーププロファイリング可否、agent コンテナ経由か library 経由か)
