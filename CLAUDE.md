# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**crier** は個人開発のアプリケーション群が共通で利用する通知基盤。呼び出し側は「通知内容」と「通知先媒体」を指定して通知送信を依頼する。

### サポートする通知チャネル

- **メール** (Email)
- **サードパーティ** (LINE, Slack, etc.)
- **SMS**
- **プッシュ通知** (Push Notification)

新しいチャネルを追加する際は、上記 4 種が並列に扱われる前提で抽象化を設計すること。特定チャネル前提のフィールド名 (例: `slackChannel`) を共通モデルに含めない。

## Repository Status

**Scaffold 完了 (2026-05-09)**: 実装層の最小骨格 (cabal multi-package + Stackage LTS 24.38 + GHC 9.10.3 + hspec/hlint/fourmolu + GitHub Actions CI) が配置済み、 `cabal build all --enable-tests` / `cabal test all` ともに exit 0。 各 module は Placeholder のみで、 Decider / Workflow / Capabilities 型クラス / Smart constructor 等の実装は実装フェーズで `Placeholder.hs` を置き換えていく。

**設計確定済み (2026-05-09)**: ADR-001 〜 ADR-013 でアーキテクチャ・技術スタック・サービス分割・モジュール構成・観測性・依存方向・payload 設計・FDM 整列構造が確定。 BC ごとドメインモデル設計書 (`docs/fixed/internal/bounded-contexts/`) と論理モデル設計書 (`docs/fixed/internal/domains/`) の二層構造を採用。 実装着手前の参照ソースとして以下を一次ソースとする:

- ADR-009: 6 BC × Cloud Run サービス分解 (旧 27 サービス → ADR-013 §13-3 で 35 deployable Cloud Run binary に上書き)
- ADR-010: monorepo + Cabal multi-package + サイドカー観測性 (cabal package 数 52、 旧 BC × 4 layer 分割は ADR-013 §13-1 で BC = 1 cabal package + 7 layer subdirectory に上書き)
- ADR-011: Shared Kernel / 依存方向ルール補足 (cabal package 数 52 → 53、 `crier-subscriber-base` 追加)
- ADR-012: payload size 軽量化と Caller rename 整合
- ADR-013: BC = 1 cabal package collapse + 1 UC = 1 Cloud Run binary + Events を BC main lib 内 module 化 (cabal package 数 53 → **10**、 deployable Cloud Run binary 数 27 → **35**、 layer 違反検査を hlint custom rule に移行)

実装層構造 (ADR-013 確定):

- **cabal package 数 = 10**: 横断 4 (`crier-kernel` / `crier-subscriber-base` / `crier-outbox-publisher` / `crier-audit-log-record-subscriber`) + BC main 6 (`crier-{dispatch,delivery,caller-management,template-management,suppression-and-opt-out,webhook-ingestion}`)
- **deployable Cloud Run binary 数 = 35**: 横断 exe 2 + UC stanza 23 + Subscriber stanza 10。 全 BC binary は所属 BC main cabal の executable stanza として定義 (`cabal install crier-{bc}:exe:<binary 名>` で個別抽出)
- **BC main lib 内部構造**: `src/Crier/{BC}/{Domain,UseCase,Subscriber,Events,ACL,Infrastructure,Capabilities}/` の 7 layer subdirectory (FDM Haskell ref §Module Structure 準拠)
- **deployable shell 配置**: `packages/{bc}/handlers/<uc-name>/Main.hs` (1 UC の shell)、 `packages/{bc}/subscribers/<sub-name>/Main.hs` (1 Subscriber の shell)。 各 Main.hs は capability bind + workflow 呼出のみを担う
- **layer 違反検査**: cabal `build-depends` ではなく `.hlint.yaml` の custom rule で機械検査 (Domain → UseCase / Infrastructure 禁止、 cross-BC は Events module のみ参照可、 等)

実装層着手時に追記:

- 開発コマンド (`cabal build all` / `cabal test all` / `fourmolu` / `hlint` の各 wrapper script、 ローカル開発フロー)
- アーキテクチャ概要 (上記 ADR と BC 設計書の参照ガイド)
- 外部サービス連携の運用構成 (Caller / Operator / Webhook Receiver の認証境界詳細)

## Domain Naming Notes (this project)

グローバルルール (`~/.claude/CLAUDE.md`) のドメインモデル命名規則に従う。本プロジェクト固有で注意すべき点:

- 通知の「種別」と「媒体 (チャネル)」を区別すること。一方を `Type` / `Kind` のような曖昧語で表現せず、`NotificationChannel` のように意味を明示する。
- 通知の識別子は `NotificationIdentifier` とし、`NotificationId` としない。
- 送信先 (recipient) は媒体ごとに値オブジェクトが異なる (メールアドレス、電話番号、Slack ユーザー ID 等)。`Recipient` を共通インターフェースとし、`Detail` / `Info` 等の含意の広い名称で束ねないこと。

## ドメインモデル設計書の記述ルール

`docs/fixed/internal/domains/` および `docs/fixed/internal/use-cases/` 配下の設計書は **実装非依存** で記述する。設計書はあくまで「ドメインモデルとしてどう表現するか」を日本語と表で述べるものであり、特定の実装言語・型システム表記・ライブラリ・ビルド環境への言及を含めない。

### 含めるべきもの

- **フィールド表**: フィールド名・論理名・型・保持数・備考の 5 列で構成
  - 「型」列は他の値オブジェクト名 (例: `MessageDispatchIdentifier`)、または `整数` / `文字列` / `真偽値` / `日時` の素朴な日本語語彙
  - 「保持数」列でカーディナリティを `1` / `0..1` / `1..N` / `0..N` と明記
- **不変条件**: フィールド表とカーディナリティで表現できない制約を箇条書きで列挙
- **バリアント表**: 取りうる種別が複数ある値オブジェクトには「以下のいずれかを取る」とした上で variant 表を載せる
- **Decider テーブル**: コマンドごとに「事前条件 / 成功時イベント / 事前条件違反時のエラー値」を列挙
- **振る舞い表**: メソッド名・引数・戻り値・区分 (ファクトリ / コマンド / クエリ / SEF) ・事前条件・事後条件・説明
- **検証失敗の表現**: 戻り値列には成功時の値を記し、失敗ケースは「説明」列または別の不変条件節で記す。エラー値の構造は専用の値オブジェクト (例: `ValidationError`、`CallerDecideError`) として定義し参照する

### 含めてはいけないもの

- **特定の実装言語の構文**: `data Foo = ...`、`type Foo = ...`、`interface Foo {}`、`class Foo`、`newtype`、関数型シグネチャ `A -> B -> C` など
- **抽象的な型システム表記** (これらも実装層の表記とみなす)
  - `Result<T, E>`、`Either<E, T>`、`Validation<T, E>`
  - `Option<T>`、`Maybe T`、`T?` (省略可能はカーディナリティ `0..1` で表現)
  - `NonEmpty<T>`、`NonEmptyList<T>` (`1..N` カーディナリティで表現)
  - `BoundedText<min, max>` 等のパラメタ化型 (制約は不変条件節で表現)
  - 型変数 (`<T>`、`<A, B>`)
- **型理論・関数型の用語**: 「sum type」「product type」「newtype」「monad」「applicative」「GADT」「opaque 型」等
- **ライブラリ名**: `effectful`、`validation`、`aeson`、`fp-ts`、`neverthrow`、`gogol-firestore` 等
- **コンパイラ・ビルドツール設定**: GHC pragma、tsconfig、Cargo feature、cabal オプション等
- **ファイルパス・モジュール構造**: `src/Domain/...`、`Foo.Bar.Baz`、`@crier/...` 等
- **具体的なコード断片**: バックティック内の関数呼び出し例も含む

実装言語・ライブラリ・モジュール構造の判断は ADR (`docs/fixed/external/adr/`) もしくはコード自体に委ねる。レビュー結果や調査メモのような meta 文書 (`docs/reviews/`) は本ルールの対象外で、実装言語固有の例示を含めてよい。
