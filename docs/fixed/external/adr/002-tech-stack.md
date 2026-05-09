# タイトル
ADR-002: 技術スタック (バックエンド Haskell / フロントエンド Next.js / IaC Terraform)

Stackage LTS 24.38 (GHC 9.10.3) ベースの Haskell + Servant をバックエンドに、TypeScript 5 + Next.js 16.2 (App Router) + React 19 + Tailwind CSS + shadcn/ui を管理コンソールのフロントエンドに、Terraform + terraform-provider-google 7.30.0 を IaC として採用する。Firestore および Pub/Sub のクライアントは公式 SDK ではなく servant-client + http-client による REST 直叩きで統一し、ADR-001 §6 の outbox-publisher を含む全コンポーネントを Cloud Run コンテナで運用する。

# ステータス
提案済み

# コンテキスト

ADR-001 で確定したベースアーキテクチャ (Cloud Run / Firestore EventStore / Pub/Sub / Eventarc Outbox / PSC + Cloud Run IAM) を実装するための **言語 / フレームワーク / ライブラリ / バージョン / IaC ツール** が未確定である。ADR-001 のコンプライアンス節では `clippy` と `ESLint` の双方が並記されており、実装言語が確定していない状態にある。ドメイン契約 (`docs/fixed/internal/domains/`) と UC (`docs/fixed/internal/use-cases/`) は CLAUDE.md「ドメインモデル設計書の記述ルール」に従い実装非依存で記述されているため、実装層の選定は本 ADR が一次決定の場となる。

加えて、ADR-001 §6 では Outbox 実装として「Eventarc trigger + Cloud Functions (outbox-publisher)」と表現したが、Cloud Functions の公式マネージドランタイムには Haskell が含まれない。本 ADR でバックエンド言語に Haskell を採用するため、ADR-001 §6 の「Cloud Functions」表記は **Eventarc が trigger する Cloud Run サービスとしての outbox-publisher** を指すものと再解釈し、本 ADR でその扱いを確定する。

考慮された主な代替案:

1. **バックエンド言語**: Rust / TypeScript (Node.js) / Haskell / Go の比較。Rust は Cloud Run コンテナでのコールドスタートが速く clippy のコンプライアンス整合があるが、Haskell の型レベル DSL (Servant) によるドメイン契約の明示性を優先した。TypeScript は Cloud Functions 公式ランタイムと相性が良いが、ADR-001 で Outbox を Cloud Run 化する選択をしたため公式ランタイム適合は決定要因にならなかった。Go は GCP クライアントライブラリのサポートが厚いが、既存ドメインモデルの代数的データ型表現と最も親和的なのは Haskell であった。
2. **GHC バージョン**: 9.12.4 (Nightly 2026-05-02 採用) / 9.10.3 (Stackage LTS 24.38) / 9.8.4 (LTS 23.28)。9.12 系は LTS 未提供のため、個人開発スケールでの依存メンテ負担を最小化する観点から LTS 24.38 を採用した。
3. **ビルドツール**: Cabal + cabal.project.freeze / Stack / Nix flake (haskell.nix)。Stack は Stackage snapshot との相性が良いが、Cabal 単体でも `with-compiler` および `cabal.project.freeze` で同等の再現性が得られる。Nix は最高の再現性を提供するが個人開発の運用コストが過大と判断した。
4. **バックエンド Web FW**: Servant + WAI/Warp / Yesod / Scotty / IHP。Servant の型レベル API DSL がドメイン契約の HTTP 表現と最も整合する。
5. **GCP クライアント (Firestore / Pub/Sub)**: REST + servant-client / gogol (auto-gen) / grpc-haskell。gogol はメンテナンス頻度が低く、grpc-haskell はストリーミング以外で複雑度が過大。REST 直叩きで統一することで HTTP client スタックを 1 系統に揃える。
6. **Cloud Functions の扱い**: Haskell + Cloud Run + Eventarc trigger に統一 / outbox-publisher のみ TypeScript Node.js ランタイム / outbox-publisher のみ Go ランタイム。言語数を増やさない方針で Cloud Run 統一を採用した。
7. **フロントエンド対象**: 本 ADR で確定する / 別 ADR に切り出す。テンプレート管理 UI などの管理コンソールが ADR-001 の「後続 ADR で扱う項目」に挙がっているため、本 ADR で技術選定を確定する。
8. **フロントエンドフレームワーク**: Next.js (App Router) / Remix / PureScript+Halogen / Elm。エコシステムの厚みと shadcn/ui のコピー&所有スタイルとの整合から Next.js を採用した。
9. **フロントエンド UI**: Tailwind + shadcn/ui / Material UI / Pages Router 維持。React Compiler 1.0 + RSC の恩恵を受けるため App Router を採用し、デザイントークンとコンポーネント所有性の観点から shadcn/ui を選定した。
10. **IaC ツール**: Terraform / Pulumi / gcloud CLI + シェルスクリプト。ADR-001 のコンプライアンス節が `terraform plan diff レビュー` および `OPA / Terraform sentinel` を前提にしているため整合性から Terraform を採用した。
11. **ライブラリのバージョン pin 粒度**: 直接依存のみ ADR に記載 / トランジティブを ADR に列挙 / カテゴリのみ ADR に記載。トランジティブクロージャを ADR 本文に列挙すると数百行となり保守できないため、ADR 本文では選定判断を要した直接依存を表で示し、トランジティブの一次ソースは `cabal.project.freeze` / `pnpm-lock.yaml` / `.terraform.lock.hcl` の 3 つの lockfile に委譲する二段構成を採用する。

# 決定

## 1. バックエンド言語: Haskell + Stackage LTS 24.38 (GHC 9.10.3)

すべてのバックエンドサービス (acceptance-service / validation-expansion-service / 4 dispatcher / outbox-publisher / 5 Subscriber) を Haskell で実装する。GHC 9.10.3 を Stackage LTS 24.38 経由で固定する。

理由: Servant の型レベル API DSL によりドメイン契約 (Decider / EventStore append / ReadRepository) を型として表現でき、HTTP 契約とドメイン契約の二重管理を回避できる。LTS 24.38 を pin することで、Servant 0.20.3.0 を含む主要ライブラリのトランジティブ依存が Stackage の curate 済み snapshot に固定され、個人開発スケールでの依存メンテ負担を最小化できる。

## 2. ビルドツール: Cabal + cabal.project.freeze

Cabal をビルドツールとし、`cabal.project` で Stackage LTS 24.38 を `import:` 経由で参照、`cabal.project.freeze` でトランジティブクロージャを git 管理下に pin する。

理由: Stack を採用しなくても、`cabal.project` の Stackage import と `cabal.project.freeze` で Stack 同等の再現性が得られる。Cabal は Hackage 任意バージョンの pin が容易で、Stackage に未収載の最新パッケージにも対応しやすい。

## 3. バックエンド Web フレームワーク: Servant 0.20.3.0 + WAI 3.2 系 + Warp 3.4 系

HTTP API の記述には Servant を使用する。サーバー実行には Warp、低レベル HTTP インタフェースは WAI を使用する。

理由: 型レベル API 仕様で Caller との契約を不変条件として表現できる。同一ライブラリで servant-client (HTTP クライアント) / servant-server (サーバー) / servant-openapi3 (仕様生成) が揃うため、Firestore および Pub/Sub の REST API クライアントもサーバーと同一スタックで構築できる。

## 4. HTTP クライアントと GCP 認証: servant-client + http-client + http-client-tls + Application Default Credentials

Firestore / Pub/Sub / Eventarc などの GCP REST API は servant-client で型安全に叩く。下位の HTTP transport は http-client + http-client-tls。認証は Cloud Run の Workload Identity から Application Default Credentials を取得し、自前の認証 middleware で Bearer JWT を Authorization ヘッダに付与する。

理由: gogol-firestore / grpc-haskell を採用しない方針 (上記コンテキスト 5)。HTTP クライアントスタックが 1 系統に揃うことで、テスト・モック・タイムアウト方針・retry policy を統一できる。GCP 認証は Cloud Run の Workload Identity が自動付与するため、アプリ内で SA キーを取り回す必要がない。

## 5. Outbox / Cloud Functions の取扱い: 全コンポーネントを Cloud Run 化

ADR-001 §6 で表現された「Cloud Functions (outbox-publisher)」は、本 ADR の決定に従い **Eventarc が trigger する Cloud Run サービス** として実装する。Cloud Functions の公式マネージドランタイム (Node.js / Python / Go / Java / Ruby / .NET / PHP) は本プロジェクトでは使用しない。

理由: バックエンド言語を Haskell に統一する方針と整合させるため、Cloud Functions 公式ランタイムに依存しない。Eventarc は Cloud Run サービスを直接 trigger できるため、Outbox の自動 trigger / 再試行 / DLQ 機能はそのまま享受できる。本決定により実装言語が Haskell + TypeScript (フロントエンドのみ) の 2 つに収束する。

## 6. Haskell ツールチェーン: hspec + hlint + fourmolu + katip

| 用途 | 採用ライブラリ |
|---|---|
| テストフレームワーク | hspec |
| Linter | hlint |
| Formatter | fourmolu |
| ロギング | katip |

理由:
- hspec は最も広く使われている BDD 風テストフレームワークで、QuickCheck / hspec-discover との統合が成熟している
- hlint は Haskell コミュニティ標準の lint ツールで、カスタムルール (`.hlint.yaml`) で本 ADR のコンプライアンス節 (Web FW 制限など) を強制できる
- fourmolu は ormolu フォーク。`fourmolu.yaml` で個人プロジェクトの好みに沿った format 設定を保持できる
- katip は構造化ログを Cloud Logging の jsonPayload 形式と整合的に出力でき、Cloud Run の自動収集と相性が良い

> **Note (2026-05-09 追記)**: 本節の「katip による構造化ログを stdout に書き Cloud Run 自動収集経由で Cloud Logging に流す」記述は、ADR-010 §10-7 で「katip → OTLP via OTel Collector sidecar → Cloud Logging」に部分上書き済み。katip の採用 (構造化ログライブラリとして) は維持。本 ADR-002 のステータス「提案済み」は維持し supersede しない。

## 7. フロントエンド: TypeScript 5 + Next.js 16.2 (App Router) + React 19

管理コンソール (テンプレート管理 UI および Caller 設定 UI を想定) を Next.js 16.2 で実装する。App Router を採用し、Pages Router は新規コードで使用しない。Cloud Run コンテナとしてデプロイし、Vercel ホスティングは使用しない (PSC 内に閉じるため)。

理由: Next.js 16.2 で Turbopack が標準・React Compiler 1.0 対応となり、開発体験 (Fast Refresh) と production ビルド時間が改善している。App Router の Server Components により API 層を薄くできる。Vercel ではなく Cloud Run にデプロイすることで、ADR-001 の PSC + IAM ネットワーク方針と整合する。

## 8. フロントエンド UI: Tailwind CSS 4 系 + shadcn/ui

スタイリングは Tailwind CSS、コンポーネント基盤は shadcn/ui を採用する。コンポーネントは `components/ui/` にコピーして所有する。

理由: Tailwind 4 系の最新 stable は Next.js 16.2 と公式互換。shadcn/ui はコピー&所有スタイルでバンドルサイズへの影響を最小化でき、デザインカスタマイズも自由。

## 9. フロントエンドツール: pnpm + Vitest + ESLint + Prettier

| 用途 | 採用ツール |
|---|---|
| パッケージマネージャ | pnpm |
| テストランナー | Vitest |
| Linter | ESLint |
| Formatter | Prettier |

`pnpm-lock.yaml` をリポジトリにコミットし、CI で `pnpm install --frozen-lockfile` を強制する。

理由: pnpm はインストール時間とディスク使用量が最も効率的。Vitest は Next.js 16.2 と互換性があり Jest より高速。ESLint + Prettier は Next.js 公式テンプレと整合。

## 10. IaC: Terraform + terraform-provider-google 7.30.0

すべての GCP リソース (Cloud Run / Firestore / Pub/Sub / Eventarc / IAM / PSC / Cloud Logging) を Terraform で管理する。`.terraform.lock.hcl` で provider バージョンを pin、State は GCS bucket backend に格納する。terraform-provider-google は 7.x 系で固定する。

理由: ADR-001 のコンプライアンス節が「Terraform plan diff レビュー」および「Terraform sentinel / OPA」を前提とするため Terraform 採用が必然。provider 7.x で本 ADR-002 が要求する `google_cloudfunctions_function` 禁止 / Cloud Run ingress = internal などの OPA 制約が記述可能。Terraform module の構造 (粒度、共通化) は本 ADR の対象外で、別 ADR または実装時の判断に委ねる。

## 11. ライブラリ pin 戦略: lockfile 三本立て

トランジティブクロージャを含むライブラリ全体を以下の 3 つの lockfile で pin する。

| 領域 | lockfile | 一次ソース |
|---|---|---|
| バックエンド (Haskell) | `cabal.project.freeze` | Stackage LTS 24.38 + Hackage |
| フロントエンド (TypeScript) | `pnpm-lock.yaml` | npm registry |
| IaC (Terraform) | `.terraform.lock.hcl` | Terraform Registry |

ADR 本文には選定に判断を要した直接依存ライブラリのみ表で記載し、これら 3 つの lockfile を「依存全体の pin」の一次ソースとして位置付ける。

理由: トランジティブクロージャを ADR 本文に列挙すると数百行となり保守不能になる。lockfile はリポジトリの真実情報源として常に最新であるべきものなので、ADR から lockfile に委譲することで「ADR と実装の二重管理」を避けられる。

## 12. 直接依存ライブラリ (選定判断を要したもの)

### バックエンド (Haskell, Stackage LTS 24.38)

| ライブラリ | バージョン | 用途 | 採用理由 |
|---|---|---|---|
| `servant` / `servant-server` / `servant-client` | 0.20.3.0 | Web FW + HTTP client | 型レベル API DSL |
| `wai` | 3.2 系 (LTS 固定) | HTTP インタフェース | Servant 直下の依存 |
| `warp` | 3.4 系 (LTS 固定) | HTTP サーバ実装 | Cloud Run コンテナ起動 |
| `http-client` / `http-client-tls` | LTS 固定 | HTTP transport | servant-client の transport |
| `aeson` | LTS 固定 | JSON | Firestore / Pub/Sub REST のシリアライズ |
| `katip` | LTS 固定 | ロギング | 構造化ログ |
| `hspec` | LTS 固定 | テスト | BDD 風テスト |
| `QuickCheck` | LTS 固定 | プロパティテスト | ドメイン不変条件の検査 |
| `time` / `uuid` / `text` / `bytestring` | LTS 固定 | 標準的値型 | 共通 |

`hlint` / `fourmolu` は build-tool であり cabal 依存には含めず、`tool-versions` (asdf) または devShell (Nix) で pin する。

### フロントエンド (TypeScript)

| ライブラリ | バージョン | 用途 | 採用理由 |
|---|---|---|---|
| `next` | 16.2.x | フレームワーク | App Router / Turbopack 標準 |
| `react` / `react-dom` | 19.x | UI ランタイム | React Compiler 1.0 対応 |
| `typescript` | 5.x 最新 | 型システム | Next.js 16.2 推奨 |
| `tailwindcss` | 4.x | スタイリング | Next.js 16.2 互換 |
| `vitest` | 最新 | テスト | Jest より高速 |
| `eslint` / `prettier` | 最新 | lint / format | Next.js 公式テンプレ整合 |
| shadcn/ui コンポーネント | コピー所有 | UI 基盤 | バンドル最小化 |

### IaC (Terraform)

| 要素 | バージョン | 用途 |
|---|---|---|
| `terraform` | 1.x 最新 stable | core |
| `hashicorp/google` | 7.30.0 系 | GCP プロバイダ |
| `hashicorp/google-beta` | 7.x 系 (必要時) | beta 機能 (Eventarc など) |

# 影響

## Positive

- Servant + Haskell の型レベル DSL によりドメイン契約と HTTP 契約を一体で管理でき、二重管理を回避できる。
- Stackage LTS 24.38 + cabal.project.freeze + pnpm-lock.yaml + .terraform.lock.hcl の三本立て pin により、ビルドの再現性が個人開発スケールで現実的に保証される。
- 全バックエンドコンポーネントを Cloud Run コンテナに統一することで、デプロイパイプラインと観測手段が単一に揃う。
- Next.js 16.2 + React 19 + Turbopack により、フロントエンド開発体験 (Fast Refresh) と production ビルド時間が最新水準。
- 言語数が Haskell + TypeScript の 2 つに収束し、認知負荷とツール管理コストが最小化される。
- Terraform で全 GCP リソースを管理することで、ADR-001 のコンプライアンス節 (OPA / sentinel / drift 検出) がそのまま実装可能。

## Negative

- Haskell の GCP エコシステムは公式 SDK が無く、Firestore / Pub/Sub / Eventarc REST API のラッパー (servant-client 上の API 型定義および認証 middleware) を自前実装する初期コストが発生する。
- Stackage LTS 24.38 は GHC 9.10.3 ベースで、最新の GHC 9.12.x の新機能 (Or patterns 等) は使用できない。LTS が EOL に近づいた時点で 9.12 系 LTS への移行 ADR が別途必要となる。
- shadcn/ui はコンポーネントをリポジトリにコピーして所有するスタイルのため、コンポーネントの security update / 機能追加を自前で追従する必要がある。
- Cloud Functions マネージドランタイムを使わないため、Eventarc → Cloud Run の trigger 設定および認証チェーン (Eventarc SA → outbox-publisher の Cloud Run IAM) を Terraform で明示的に組む必要があり、Cloud Functions の自動 trigger より一段手数が増える。
- Haskell エンジニアの採用市場は他言語より狭い。本プロジェクトは個人開発であるため許容するが、外部受託や OSS 化を将来検討する場合に再評価が必要。
- フロントエンドを Cloud Run にデプロイする選択により、Vercel ホスティングの edge 配信および ISR の高度機能を一部諦める。

# コンプライアンス

各決定の順守を以下の方法で確認する。

| 決定 | 確認方法 | 自動化可否 |
|---|---|---|
| GHC 9.10.3 / Stackage LTS 24.38 を pin | `cabal.project` の Stackage import URL を CI で検査 | 自動 |
| `cabal.project.freeze` がリポジトリにコミットされ最新 | CI で `cabal freeze` 実行後 `git diff --exit-code cabal.project.freeze` を assert | 自動 |
| バックエンドの Web FW は Servant + WAI + Warp に限定 | hlint カスタムルール (`yesod-*` / `scotty` / `IHP.*` の import を `error` 設定で禁止) | 自動 |
| Cloud Functions マネージドランタイムを使わない | Terraform で `google_cloudfunctions_function` および `google_cloudfunctions2_function` リソース利用を OPA / sentinel ポリシーで禁止 | 自動 |
| outbox-publisher 以外で Pub/Sub publish クライアントの import 禁止 | hlint カスタムルール (Pub/Sub publish API の servant-client 由来モジュール import を outbox-publisher 以外で禁止) | 自動 |
| Firestore / Pub/Sub クライアントは REST + servant-client に統一 | hlint カスタムルール (`Network.Google.*` (gogol) / `Network.GRPC.*` (grpc-haskell) の import 禁止) | 自動 |
| HTTP クライアント認証は Application Default Credentials 経由 | コードレビュー + 認証 middleware を共通モジュール `Crier.Gcp.Auth` に集約し、SA キーを Authorization ヘッダに直接設定する箇所を hlint で禁止 | 半自動 |
| Next.js 16.2.x / React 19.x を pin | `package.json` の version range と `pnpm-lock.yaml` を CI で検査 | 自動 |
| `pnpm-lock.yaml` がリポジトリにコミットされ最新 | CI で `pnpm install --frozen-lockfile` を実行し失敗で fail | 自動 |
| App Router を使用 (Pages Router を新規追加しない) | `pages/` ディレクトリの存在を CI で検出して fail | 自動 |
| UI フレームワークは Tailwind + shadcn/ui に限定 | ESLint ルール `no-restricted-imports` で `@mui/*` / `@chakra-ui/*` / `antd` などの import を禁止 | 自動 |
| Terraform google provider は 7.x 系で pin | `.terraform.lock.hcl` を CI で検査、provider 行の version 制約と一致確認 | 自動 |
| 全 GCP インフラを Terraform 経由でデプロイ (gcloud CLI 直接操作禁止) | drift 検出 (`terraform plan` で diff があれば CI fail)、デプロイログから `gcloud` コマンド呼出を grep で検出 | 自動 |
| フロントエンドは Cloud Run コンテナでデプロイ (Vercel 不使用) | Terraform に Vercel 連携リソースが存在しないこと / `next.config` に Vercel adapter が含まれないこと | 自動 |
| バックエンドのテストは hspec で記述 | `tasty` / `hunit` 単独の import を hlint で禁止 (hspec 配下からの再エクスポートは許可) | 自動 |
| バックエンドの format は fourmolu で統一 | CI で `fourmolu --mode check` を実行 | 自動 |

逸脱が必要な場合は別 ADR を起こし、本 ADR の該当決定の「破棄」または「上書き」を明示する。

# 備考

- 著者: lihs
- 承認日:
- 承認者: lihs
- 最終更新日: 2026-05-09
- 変更点: 初版作成
- 2026-05-09: ADR-009/010/011/012 連動で §6 に脚注追加 (ステータス supersede なし)

## 後続 ADR で扱う項目 (本 ADR の対象外)

- バックエンドの module / ディレクトリ構成 (各サービスの cabal package 分割粒度、共通モジュール `Crier.Gcp.*` の境界)
- フロントエンドの page / route 構成および認証フロー (NextAuth.js v5 / Firebase Auth / 自前実装の選定)
- Terraform module の構成 (環境分離、共通 module の粒度、root module の置き場所)
- 監視・観測の詳細 (Cloud Logging のクエリ規約、Cloud Trace の sampling、Sentry / Datadog 等の外部 SaaS 利用の是非)
- secret 管理 (Secret Manager / GCS / 環境変数の使い分け、ローテーション方針)
- CI/CD ツール (GitHub Actions / Cloud Build / Cloud Deploy の選定および pipeline 構成)
- ADR-001 §6 の文面修正 (本 ADR で意味的に上書きしているため、ADR-001 の本文修正は別タスクで実施)
- LTS 移行ポリシー (Stackage LTS 24.x が EOL に近づいた時点での 9.12 系または以降の LTS への移行手順)
