# タイトル
ADR-013: BC = 1 cabal package + multi-exe stanza への collapse、 1 UC = 1 Cloud Run deployable 化、 Events を BC main lib 内 module へ — Functional Domain Modeling (Wlaschin DMMF) 整列リファクタ

ADR-009 §9-7 で確定した「27 サービス棚卸し (1 API サービスが複数 UC を host)」、 ADR-010 §10-2 / §10-4 / §10-5 で確定した「BC × 4 layer (`crier-{bc}-{domain,events,acl,infra}`) cabal package 分割」、 ADR-011 §11-2 で確定した「cabal package 数 53」 を、 Functional Domain Modeling (Wlaschin DMMF) のベストプラクティスに合わせて以下に上書きする:

1. **BC = 1 cabal package + multi-exe stanza** に collapse、 内部は `src/Crier/{BC}/{Domain,UseCase,Subscriber,Events,ACL,Infrastructure,Capabilities}/` の 7 サブディレクトリ
2. **1 UseCase = 1 Cloud Run deployable binary、 1 Subscriber = 1 Cloud Run deployable binary** (caller-dispatch-api 等 API 集約サービスを廃止)
3. **Events を BC main lib 内 `Crier.{BC}.Events.*` module として同居** (cross-BC 参照は events module のみ許可、 機械検査は cabal `build-depends` から hlint custom rule に移行)
4. **cabal package 数 53 → 10** (横断 4 + BC main 6)、 deployable Cloud Run binary 数 35 (横断 exe 2 + UC stanza 23 + Sub stanza 10)

本 ADR は ADR-009 §9-4 / §9-7、 ADR-010 §10-2 / §10-4 / §10-5、 ADR-011 §11-2 を補足上書きする宣言型 ADR であり、 対象 ADR を supersede しない (各 ADR のステータス「提案済み」 「承認済み」 は維持)。

# ステータス
提案済み

# コンテキスト

ADR-009 で 27 サービス分解、 ADR-010 で「monorepo + Cabal multi-package + BC ごとモデル独立 + Shared Kernel + Published Language events 分離」、 ADR-011 で `crier-subscriber-base` 追加で cabal package 数 53 と確定済み。 これらの実装着手段階で Functional Domain Modeling (Scott Wlaschin "Domain Modeling Made Functional", 2018) のベストプラクティス (`functional-domain-modeling` skill / `references/haskell.md` §Module Structure) との整合性を再評価した結果、 以下の問題が判明した。

1. **FDM の単一 src/ ツリー原則との衝突**: FDM Haskell リファレンスは `src/Crier/{Domain,Application,Capabilities,Infrastructure,Web}/` 形式の単一 src/ ツリーを推奨し、 「pure 関数核 (Domain + Application = UseCase) を 1 ヶ所に集めて imperative shell (Infrastructure + Web) と物理的に分離する」 ことをコア原則とする。 旧 ADR-010 §10-5 の「BC × 4 cabal package (`crier-{bc}-{domain,events,acl,infra}`) 分割」 は機械検査利益はあるものの、 1 BC 内で Domain 型 / UseCase workflow / Subscriber handler / Events / ACL / Infrastructure が複数 cabal package に分散し、 cross-package import の頻度が高くなり、 pure 関数核の凝集が阻害される。

2. **1 API サービスが複数 UC を host する設計の deployment 観点での問題**: 旧 ADR-009 §9-7 では `caller-dispatch-api` が 4 UC (message-dispatch / get-dispatch / search-dispatches / cancel-dispatch) を 1 サービスで host する集約方針を取った。 これは Cloud Run service / IAM binding 数を抑える利点がある一方、 (a) UC ごとの scale 独立性が無い、 (b) UC ごとの capability 仕込み (Postgres pool / Pub/Sub client) が同居して startup overhead 増加、 (c) deployment 単位と UC 単位が一致せず観測性 dashboard / SLO の粒度がぼやける、 などの問題がある。 個人開発スケール かつ Cloud Run の per-request 課金モデルでは「UC ごと独立 binary」 のコストペナルティはほぼゼロで、 利益 (deployment isolation / scale 独立性 / startup 軽量化) のみが残る。

3. **cabal package 数 53 の運用負荷**: Hackage publish しないモノレポ専用 cabal package を 53 個に分割すると、 cabal solver の依存解決時間 / `cabal build all` の build graph 認知負荷 / hie.yaml cradle entry 数 (lib + test = 100 超) が増大する。 4-layer 分割の利益 (cabal による layer 違反検査) は hlint custom rule で代替可能なため、 collapse でトレードオフがプラスに転じる。

主な検討対象と考慮した代替案:

1. **cabal package 分割粒度**: BC × 4 layer 維持 (旧) / BC × 1 lib + Events 別 cabal lib / BC × 1 lib (Events 同居)。 BC × 4 layer 維持は本 ADR §コンテキスト 1 で却下。 Events 別 cabal lib (Published Language 隔離) はクロス BC 参照範囲を cabal で強制できる利点があるが、 hlint custom rule (`Crier.{BC}.{Domain,UseCase,...}.*` から他 BC への import 禁止 + `Crier.{BC}.ACL.*` から `Crier.{BC'}.Events.*` のみ許可) で機能等価。 BC × 1 lib (Events 同居) を採用し cabal package 数を最小化する。
2. **deployable executable 構成**: 1 UC = 1 cabal exe package / 1 UC = 1 executable stanza (BC cabal 内). 別 cabal package 化は cabal target name と Docker image name が 1:1 対応する明快さがあるが、 BC main cabal package 内 executable stanza 集約は cabal package 数を最小化しつつ binary 単位 deployable を維持できる (`cabal install crier-{bc}:exe:crier-{bc}-uc-{name}` で 1 binary 抽出可能)。 後者を採用。
3. **layer 違反検査手段**: cabal `build-depends` (旧 ADR-010 §10-5) / hlint custom rule / 両方併用。 cabal 強制は collapse で失われるため、 hlint custom rule に移行する。 両方併用は 4 layer 分割を維持する必要があり矛盾。
4. **Events 配置**: 別 cabal lib (旧 ADR-010 §10-4) / BC main lib 内 module / Domain 内 module。 別 cabal lib は §コンテキスト 1 / 代替 1 と整合せず却下。 Domain 内 module は Events を「公開 Published Language」 と「内部 Domain 型」 で区別できなくなる。 BC main lib 内 `Crier.{BC}.Events.*` 専用 module として同居し、 cross-BC 参照は events module のみ許可する形が中庸。

# 決定

## 13-1. BC = 1 cabal package + multi-exe stanza に collapse する

旧 ADR-010 §10-5 の `crier-{bc}-{domain,events,acl,infra}` 4 cabal package 分割を、 BC ごと 1 cabal package (`crier-{bc}`) に collapse する。 内部は以下の 7 サブディレクトリで FDM Haskell ref §Module Structure 準拠の単一 src/ ツリーに整列する。

```
packages/{bc}/
├── crier-{bc}.cabal              library + N executable stanzas + test-suite spec
├── src/Crier/{BC}/
│   ├── Domain/                   集約 / 値オブジェクト / Decider (pure)
│   ├── UseCase/                  workflow 関数 (pure、 capability 引数で受け取り)
│   ├── Subscriber/               Pub/Sub trigger handler の pure 部分
│   ├── Events/                   Published Language (DomainEvent + JSON envelope)
│   ├── ACL/                      内部 ACL (他 BC events 翻訳)
│   ├── Infrastructure/           Firestore / Pub/Sub adapter (impure shell)
│   └── Capabilities/             port (type class) 宣言
├── handlers/<uc-name>/Main.hs    1 UC = 1 deployable shell
├── subscribers/<sub-name>/Main.hs  1 Subscriber = 1 deployable shell
└── test/                         spec ミラー (hspec-discover)
```

横断 (cross-cutting) 4 packages (`crier-kernel` / `crier-subscriber-base` / `crier-outbox-publisher` / `crier-audit-log-record-subscriber`) は ADR-010 §10-3 / ADR-011 §11-2 の構造を維持する。

## 13-2. Events を BC main lib 内 module として同居させる

旧 ADR-010 §10-4 の「events を独立 cabal lib (`crier-{bc}-events`) として公開し、 他 BC は events のみ参照可」 を、 「BC main lib 内 `Crier.{BC}.Events.*` module として同居、 cross-BC 参照は events module のみ許可」 に変更する。

機械検査は cabal `build-depends` から hlint custom rule に移行:
- `Crier.{BC}.ACL.*` から他 BC の `Crier.{BC'}.Events.*` への import は **許可**
- `Crier.{BC}.ACL.*` から他 BC の `Crier.{BC'}.{Domain,UseCase,Subscriber,Infrastructure,Capabilities}.*` への import を **禁止**
- `Crier.{BC}.{Domain,UseCase,Subscriber,Infrastructure,Capabilities}.*` から他 BC の任意 module への import を **禁止** (events も非経由)

## 13-3. 1 UseCase / 1 Subscriber = 1 Cloud Run deployable binary

旧 ADR-009 §9-7 の 27 サービス棚卸し (caller-dispatch-api / operator-caller-api / 4 dispatcher / 4 webhook handler 系 API 集約サービス) を廃止し、 以下に上書きする:

| 区分 | 数 | 内訳 |
|---|---|---|
| 横断 deployable (ADR-009 §9-5 維持) | 2 | `crier-outbox-publisher`、 `crier-audit-log-record-subscriber` |
| BC UseCase deployable (新) | 23 | `docs/fixed/internal/use-cases/*.md` の 23 ファイル × 1 binary |
| BC Subscriber deployable (新、 ADR-009 §9-4 派生) | 10 | `docs/fixed/internal/subscribers/*.md` の 11 ファイルから横断 audit-log-record を除く 10 ファイル × 1 binary |
| **合計 deployable Cloud Run binary** | **35** | |

各 deployable は BC main cabal package 内の executable stanza として定義し、 main-is は `handlers/<uc-name>/Main.hs` または `subscribers/<sub-name>/Main.hs` に配置する。 各 Main.hs は **shell** として、 BC main lib の workflow 関数 (`Crier.{BC}.UseCase.{UCName}` / `Crier.{BC}.Subscriber.{SubName}`) を import し、 capabilities (Postgres pool / Pub/Sub client / Cloud Logging 等) を bind して起動する。

cabal target naming: `cabal install crier-{bc}:exe:crier-{bc}-uc-{uc-name}` で個別 binary を抽出。 Docker image build / Cloud Run deployment は binary 単位で行う。

### BC ごとの UC / Subscriber 内訳

| BC | UC stanza | Sub stanza | 旧 ADR-009 §9-7 サービス | 上書き後 |
|---|---|---|---|---|
| Dispatch | 6 | 1 | `caller-dispatch-api` (4 UC), `dispatch-validation-expansion-service` (2 UC), `dispatch-counter-update-subscriber` | 6 UC binary + 1 Sub binary = 7 |
| Delivery | 5 | 3 | `operator-message-api` (2 UC), 4 dispatcher (= 1 UC `send-message` を実態 split), `message-enqueue-subscriber` (= UC `enqueue-message` 同等), `message-retry-schedule-subscriber` (= UC `retry-message` 同等), `message-cascade-cancel-subscriber` | 5 UC binary + 3 Sub binary = 8 |
| CallerManagement | 7 | 3 | `caller-self-api` (1 UC), `operator-caller-api` (6 UC), `caller-pii-retention-purge-subscriber`, `caller-webhook-notify-subscriber`, `system-automatic-archive-subscriber` | 7 UC binary + 3 Sub binary = 10 |
| TemplateManagement | 3 | 0 | `caller-template-api` (3 UC) | 3 UC binary |
| SuppressionAndOptOut | 1 | 3 | `operator-suppression-api` (1 UC), 3 Subscriber | 1 UC binary + 3 Sub binary = 4 |
| WebhookIngestion | 1 | 0 | `email-webhook-receiver`, `sms-webhook-receiver`, `email-webhook-handler-subscriber`, `sms-webhook-handler-subscriber` (= UC `handle-provider-webhook` を実態 split) | 1 UC binary (`handle-provider-webhook` で email / sms 共通処理) |

WebhookIngestion BC の `handle-provider-webhook` UC は 1 binary に統合される。 SendGrid (ECDSA) / Plivo (HMAC-SHA256) / FCM / APNs / LINE / Slack 等のプロバイダ別署名検証は同 binary 内で route / Capability dispatch する。 旧 ADR-009 §9-7 で receiver と handler-subscriber が別サービスだった理由 (公開 ingress vs 内部 trigger の分離) は、 **同 binary 内で HTTP endpoint と内部処理を組合せる構成** で代替する。 ingress 設定は Cloud Run service レベルではなく URL path レベルで分離する。

Delivery BC の `send-message` UC も同様に 4 channel (email / sms / push / thirdparty) を 1 binary 内で channel router で分岐する。 旧 4 dispatcher の障害分離方針は、 **同 binary 内で channel ごと thread / async 分離 + circuit breaker per channel** で代替する。

## 13-4. Layer 違反検査を hlint custom rule に移行

旧 ADR-010 §10-5 の cabal `build-depends` 機械検査 (4-layer 分割で表現) を、 hlint custom rule に移行する。 制約:

| ルール | 範囲 |
|---|---|
| Domain は最下層 | `Crier.{BC}.Domain.*` から `Crier.{BC}.{UseCase,Subscriber,ACL,Infrastructure,Capabilities,Events}.*` への import を error |
| UseCase / Subscriber は Capabilities 経由で Infra を参照 | `Crier.{BC}.{UseCase,Subscriber}.*` から `Crier.{BC}.Infrastructure.*` への直接 import を error (`Crier.{BC}.Capabilities.*` 経由のみ許可) |
| Events は Domain と Capabilities のみに依存 | `Crier.{BC}.Events.*` から `Crier.{BC}.{UseCase,Subscriber,ACL,Infrastructure}.*` への import を error |
| ACL は他 BC events と自 BC Domain を変換 | `Crier.{BC}.ACL.*` から `Crier.{BC}.{UseCase,Subscriber,Infrastructure}.*` への import を error |
| Capabilities は Domain 型のみを参照 | `Crier.{BC}.Capabilities.*` から `Crier.{BC}.{UseCase,Subscriber,ACL,Infrastructure}.*` への import を error |
| Cross-BC は Events のみ | `Crier.{BC}.{Domain,UseCase,Subscriber,Infrastructure,Capabilities}.*` から他 BC の任意 module への import を error |
| Cross-BC ACL は Events のみ | `Crier.{BC}.ACL.*` から他 BC の `Crier.{BC'}.Events.*` のみ許可、 `Crier.{BC'}.{Domain,UseCase,Subscriber,ACL,Infrastructure,Capabilities}.*` への import を error |

`.hlint.yaml` の `- modules:` セクションで上記を BC ごとに展開する。 雛形は scaffold で配置済み (`/Users/lihs/workspace/crier/.hlint.yaml` 末尾コメント参照)、 BC ごとの完全展開は実装フェーズの追加タスクとする。

## 13-5. cabal package 数を 53 → 10 に更新する

旧 ADR-011 §11-2 で確定した cabal package 数 53 (旧 ADR-010 §10-5 の 52 から `crier-subscriber-base` 追加で 53) を、 本 ADR で **10** に更新する:

| 区分 | 数 |
|---|---|
| `crier-kernel` (Shared Kernel) | 1 |
| `crier-subscriber-base` (横断 lib、 ADR-011 §11-2 維持) | 1 |
| `crier-outbox-publisher` (横断 exe) | 1 |
| `crier-audit-log-record-subscriber` (横断 exe) | 1 |
| BC main lib (各 BC × 1 cabal package、 内部に多数の executable stanza) × 6 BC | 6 |
| **合計 cabal packages** | **10** |
| **合計 deployable Cloud Run binary** (横断 exe 2 + BC executable stanza 33) | **35** |

CI assert は `count(cabal.project の packages 列挙) == 10` を維持。 deployable binary 数の assert (35) は別途追加候補。

## 13-6. 旧 ADR への補足宣言

ADR-009 §9-6 が ADR-001 §2 を、 ADR-011 §11-6 が ADR-010 §10-3 / §10-4 / §10-5 および ADR-009 §9-9 を、 ADR-012 §12-3 が ADR-011 §11-1 / §11-5 および ADR-010 §10-4 を補足したのと同形式で、 本 ADR は以下を補足する。 各対象 ADR は supersede しない (ステータス維持)。

### ADR-009 §9-4 (Subscriber 11 種を独立 Cloud Run) への補足

11 deployable binary 数は **維持** する (10 BC sub + 1 横断 audit-log)。 ただし旧 ADR-009 §9-4 が「11 個の独立 cabal package」 を含意していた点を、 本 ADR §13-3 で「BC main cabal package 内の executable stanza として定義 (横断 audit-log のみ独立 cabal package)」 に上書きする。

### ADR-009 §9-7 (27 サービス棚卸し表) への補足

旧 §9-7 の 27 サービス棚卸し (caller-dispatch-api / operator-caller-api / 4 dispatcher / 4 webhook 系 API 集約) を本 ADR §13-3 で **35 deployable Cloud Run binary** に上書きする。 旧表の API 集約サービス名 (caller-dispatch-api 等) は本 ADR で廃止。 §9-8 / §9-9 の Mermaid 図中の API 集約サービス参照は陳腐化、 別タスクで設計書修正 (§13-7 連動)。

### ADR-010 §10-2 (BC ごと独立 domain library) への補足

「BC ごと独立 domain library (`crier-{bc}-domain` × 6)」 を本 ADR §13-1 で「BC ごと 1 cabal package (`crier-{bc}` × 6) 内の `Crier.{BC}.Domain.*` module」 に上書き。 「BC ごとモデル独立」 の方針は **維持** (Caller の PII / Webhook / archive 状態を CallerManagement BC のみが扱い、 Dispatch BC は CallerSnapshot のみを扱う等の論理的分離は変わらない)。

### ADR-010 §10-4 (events を独立 cabal lib として公開) への補足

「events を独立 cabal lib (`crier-{bc}-events`) として公開し他 BC は events のみ参照可」 を本 ADR §13-2 で「BC main lib 内 `Crier.{BC}.Events.*` module、 cross-BC 参照は events module のみ許可、 機械検査は hlint custom rule」 に上書き。 「Published Language として events を Cross-BC 唯一の参照経路にする」 方針は **維持** (実装手段が cabal → hlint に変わる)。

### ADR-010 §10-5 (cabal 4 layer 分割 + 依存方向ルール表) への補足

「cabal 4 layer 分割 (`crier-{bc}-{domain,events,acl,infra}`) と依存方向ルール表」 を本 ADR §13-1 / §13-4 で「BC = 1 cabal package + module 階層 + hlint custom rule での layer 強制」 に上書き。 cabal package 数 52 → 53 (ADR-011 §11-2) → **10** (本 ADR §13-5)。

### ADR-011 §11-2 (cabal package 数 53) への補足

`crier-subscriber-base` の cross-cutting 配置と Subscriber 共通インターフェース所在は **維持** (本 ADR §13-1 で横断 4 packages に含めた)。 cabal package 数 52 → 53 → **10** (本 ADR §13-5)。

### 対象 ADR のステータス

ADR-009 のステータス「提案済み」、 ADR-010 のステータス「提案済み」、 ADR-011 のステータス「提案済み」、 ADR-001 のステータス「承認済み」 をそれぞれ維持する。 本 ADR は対象 ADR を supersede しない。

## 13-7. 派生する設計書修正タスクの宣言

本 ADR の発行と連動して以下の設計書修正タスクを実施する。 これらは別タスクで実行し、 本 ADR 自体は決定の宣言のみを担う。

### BC 設計書 (`bounded-contexts/{bc}/README.md`) の「対応サービス」 表更新

旧 ADR-009 §9-7 の API 集約サービス名 (caller-dispatch-api 等) を、 本 ADR §13-3 の UC ごと binary 名 (crier-dispatch-uc-message-dispatch 等) に置き換える。 影響ファイル:

- `bounded-contexts/dispatch/README.md`
- `bounded-contexts/delivery/README.md`
- `bounded-contexts/caller-management/README.md`
- `bounded-contexts/template-management/README.md`
- `bounded-contexts/suppression-and-opt-out/README.md`
- `bounded-contexts/webhook-ingestion/README.md`

### `docs/reviews/` の uc-service-matrix.md 生成

ADR-009 §備考フォローアップタスク 3 の「23 UC × 27 サービス対応表」 は、 本 ADR §13-3 で 1:1 化されたため不要。 代わりに「23 UC + 10 BC Subscriber + 2 横断 = 35 deployable binary 棚卸し表」 を `docs/reviews/uc-service-matrix.md` に生成する。

### CLAUDE.md の Repository Status 更新

ADR-013 確定により実装層 scaffold 構造 (BC = 1 cabal package + multi-exe stanza) が確定した旨を 1 文追記。 cabal package 数 (10) と deployable binary 数 (35) を併記。

# 影響

## Positive

- FDM Haskell ref §Module Structure 準拠の単一 src/ ツリーに整列、 pure 関数核 (Domain + UseCase + Subscriber + Events) と impure shell (Infrastructure + handlers/.../Main.hs + subscribers/.../Main.hs) の物理分離が明確化。 BC 内の Domain 型 / UseCase workflow / Subscriber handler 間の cross-package import が消滅し、 cohesion が向上。
- 1 UC = 1 deployable binary により、 Cloud Run deployment / scale / IAM 設定 / 観測性 SLO の粒度が UC 単位で独立管理可能。 startup 時の capability 仕込みも UC ごとに最小化される。
- cabal package 数 53 → 10 で cabal solver 時間 / `cabal build all` build graph 認知負荷 / hie.yaml cradle entry 数が大幅減 (約 1/5)。
- BC × 利用者層の両軸乗積に基づく旧 27 サービス棚卸しが、 UC × 利用者層の単純積 (UC ごとに利用者層が一意に決まる) に簡素化。
- Events を BC main lib 内 module 化することで、 Domain 型と Events の組 (Decider が消費する Command と発行する Event が同一 module 内) の凝集が向上。 Decider 実装時に events を別 package から import するボイラープレートが消滅。

## Negative

- cabal `build-depends` での layer 違反機械検査 (旧 ADR-010 §10-5) が hlint custom rule に移行。 hlint を CI で必ず走らせないと layer 違反が catch されない (cabal は layer 違反を検出しない)。 既存 CI workflow は hlint step を含むため運用上の差は最小だが、 開発者が手元 cabal build のみで PR 出すと layer 違反が見逃される可能性。
- BC 全体 (1 cabal package) を build しないと個別 binary が build できない。 旧 4-layer 分割では UC exe 単独 build が可能だったが、 v3 では BC main lib + 該当 exe stanza の両方が必要。 ただし cabal incremental build により実時間差は小さい。
- ADR-009 §9-7 の Mermaid 図 (§9-8 / §9-9) 中の API 集約サービス名 (caller-dispatch-api 等) が陳腐化。 別タスク (本 ADR §13-7) で BC 設計書 README の「対応サービス」 表更新が必要。 ADR 本文の Mermaid 修正は ADR の supersede 方針 (本 ADR §13-6 で対象 ADR は supersede しない) と整合させるため、 ADR 本文修正は行わず脚注追加のみとする。
- WebhookIngestion BC の `handle-provider-webhook` UC が email / sms (将来 push / line / slack 拡張) を 1 binary に集約するため、 1 プロバイダの障害が他プロバイダに波及するリスクが旧 receiver / handler-subscriber 分離より高い。 channel ごと circuit breaker / async 分離で緩和するが、 設計検討は実装フェーズで継続。
- Delivery BC の `send-message` UC も同様に 4 channel を 1 binary に集約するため、 外部プロバイダ障害 (SendGrid / Plivo / FCM / APNs / LINE / Slack) の隔離方針が重要となる。 同 binary 内 channel router + per-channel circuit breaker で対応 (実装フェーズ)。
- ADR を読む際に ADR-009 / ADR-010 / ADR-011 / 本 ADR の併読が必要。 旧 ADR 群との不整合は本 ADR §13-6 補足宣言節と各 ADR への脚注 (§13-8 連動タスク) で吸収。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| §13-1 cabal package 数 = 10 | CI で `cabal.project` の packages 列挙数が 10 であることを assert (`grep -cE '^  packages/' cabal.project` = 10) | 自動 |
| §13-1 BC = 1 cabal package + 7 layer サブディレクトリ | CI で `find packages/{bc}/src/Crier/{BC}/{Domain,UseCase,Subscriber,Events,ACL,Infrastructure,Capabilities} -type d` が全 6 BC × 7 layer = 42 ディレクトリ存在することを assert | 自動 |
| §13-2 Events を BC main lib 内 module 化 | `Crier.{BC}.Events.*` 以外の他 BC からの import を hlint custom rule で error | 自動 |
| §13-3 1 UC / 1 Subscriber = 1 deployable binary | cabal の executable stanza 数 = UC 23 + Sub 10 + 横断 exe 2 = 35 を CI で assert (`grep -c '^executable' packages/**/*.cabal`) | 自動 |
| §13-4 layer 違反検査の hlint 移行 | `.hlint.yaml` に layer 違反検査ルール (§13-4 の表) が含まれることを CI で grep 検査。 hlint 実行ステップが CI workflow に存在することを併せて確認 | 自動 |
| §13-5 cabal package 数 10 | §13-1 の自動 assert で兼用 | 自動 |
| §13-6 旧 ADR 脚注の整合性 | レビュー時に本 ADR-013 への参照が ADR-001 §2 / ADR-009 §9-4 / §9-7 / §備考 / ADR-010 §10-2 / §10-4 / §10-5 / §備考 / ADR-011 §11-2 / §11-6 / §備考 の脚注で言及されていることを確認 | 手動 |
| §13-7 BC 設計書修正の実施 | `bounded-contexts/{bc}/README.md` の「対応サービス」 表に caller-dispatch-api 等の API 集約サービス名が含まれず UC ごと binary 名のみが記述されていることを CI で grep 検査 | 自動 |

逸脱が必要な場合は別 ADR を起こし、 本 ADR の該当決定の「破棄」 または「上書き」 を明示する。

# 備考

- 著者: lihs
- 承認日: 未確定 (ステータス: 提案済み)
- 承認者: 未確定
- 最終更新日: 2026-05-09
- 変更点: 初版作成

## フォローアップタスク

1. **ADR-001 §2 既存脚注への追記**: 既存「Subscriber 5 種 → ADR-009 §9-6 で 11 種に部分上書き」 脚注に「サービス分割は本 ADR-013 で 1 UC = 1 Cloud Run binary に再上書き」 を追記。 ADR-001 のステータスは「承認済み」 を維持し supersede しない。
2. **ADR-009 §9-4 / §9-7 / §備考への脚注追加**: §9-4 に「Subscriber は 11 deployable binary を維持しつつ、 横断 audit-log のみ独立 cabal package、 残 10 は BC main cabal package 内 executable stanza に上書き (ADR-013 §13-3)」、 §9-7 に「27 サービス棚卸しを 35 deployable Cloud Run binary に上書き (ADR-013 §13-3)、 caller-dispatch-api 等 API 集約サービスは廃止」、 §備考に「2026-05-09: ADR-013 連動で §9-4 / §9-7 を上書き、 §9-8 / §9-9 の Mermaid 図中 API 集約サービス名は陳腐化」 を追記。 ADR-009 のステータスは「提案済み」 を維持し supersede しない。
3. **ADR-010 §10-2 / §10-4 / §10-5 / §備考への脚注追加**: §10-2 に「BC ごとモデル独立は維持、 cabal 表現は『BC × 4 lib package』 → 『BC × 1 lib package + 7 layer module』 に上書き (ADR-013 §13-1)」、 §10-4 に「events 配置は『独立 cabal lib』 → 『BC main lib 内 `Crier.{BC}.Events.*` module + hlint custom rule で cross-BC 参照制約』 に上書き (ADR-013 §13-2)」、 §10-5 に「cabal 4 layer 分割と依存方向ルール表は collapse、 layer 強制は hlint custom rule に移行 (ADR-013 §13-4)。 cabal package 数 52 → 53 → 10」、 §備考に「2026-05-09: ADR-013 連動で §10-2 / §10-4 / §10-5 を上書き」 を追記。 ADR-010 のステータスは「提案済み」 を維持し supersede しない。
4. **ADR-011 §11-2 / §11-6 / §備考への脚注追加**: §11-2 に「`crier-subscriber-base` の cross-cutting 配置は維持、 cabal package 数 52 → 53 → 10 に再更新 (ADR-013 §13-5)」、 §11-6 に「ADR-013 §13-6 で本 ADR-011 §11-2 と ADR-010 §10-3 / §10-4 / §10-5 + ADR-009 §9-4 / §9-7 がさらに上書きされた」、 §備考に「2026-05-09: ADR-013 連動で §11-2 を上書き」 を追記。 ADR-011 のステータスは「提案済み」 を維持し supersede しない。
5. **BC 設計書修正タスク** (本 ADR §13-7 連動): 6 BC の README.md の「対応サービス」 表を UC ごと binary 名に更新。 別 PR で実施。
6. **uc-service-matrix.md 生成** (本 ADR §13-7 連動): `docs/reviews/uc-service-matrix.md` に 35 deployable binary 棚卸し表を生成。 別タスク。
7. **CLAUDE.md Repository Status 更新** (本 ADR §13-7 連動): cabal package 数 (10) と deployable binary 数 (35) を Repository Status に追記。 別タスク。

## 後続 ADR で扱う項目 (本 ADR の対象外)

- 各 layer の具体実装 (Decider / Workflow / Capabilities type class / Smart constructor)
- hlint custom rule の BC ごと完全展開 (本 ADR §13-4 では方針のみ、 BC ごとの具体ルール展開は別タスク)
- Cloud Run multi-container サイドカー設定 (ADR-010 §10-6 を継承)
- 観測性 SLI / SLO 数値設計 (ADR-010 §後続項目を継承)
- WebhookIngestion BC `handle-provider-webhook` UC の channel router 詳細 (1 binary 内で email / sms / push / line / slack 等を分岐する設計)
- Delivery BC `send-message` UC の channel router + per-channel circuit breaker 詳細 (1 binary 内で 4+ channel を分岐する設計)
- 旧 ADR-009 §9-7 で前提とされていた API 集約サービス前提のドキュメント (`docs/fixed/internal/bounded-contexts/{bc}/README.md` の「対応サービス」 表) の更新 (本 ADR §13-7 連動別タスク)
