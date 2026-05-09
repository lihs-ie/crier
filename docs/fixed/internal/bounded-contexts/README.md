# Bounded Context 設計書

ADR-009 で確定した 6 Bounded Context (Dispatch / Delivery / CallerManagement / TemplateManagement / SuppressionAndOptOut / WebhookIngestion) と、ADR-010 で確定した「BC ごとモデル独立 + Shared Kernel + ACL 配置ルール」に基づく、BC ごとの実装モデル設計書を本ディレクトリに配置する。

## 位置付け

本ディレクトリの設計書は、各 BC が実装層で持つドメイン表現の仕様である。`docs/fixed/internal/domains/` の論理モデル (BC 横断の参照仕様) を各 BC が必要に応じて部分採用・別表現で実装することを認め、その結果として BC ごとに異なるドメインモデルが存在することを明示する。

論理モデルと BC 内モデルの関係:

| ドキュメント | 役割 | 例 |
|---|---|---|
| `docs/fixed/internal/domains/caller.md` | BC 横断の論理モデル (Caller の全責務を 1 集約で表現) | `Caller` フル集約 (`identifier` / `state` / `serviceAccountEmail` / `webhookConfiguration` / `suspension` / `revocation` / `archival`) |
| `docs/fixed/internal/bounded-contexts/caller-management/caller.md` | CallerManagement BC が実装する Caller 集約 (論理モデル準拠のフル表現) | 論理モデルと一致 |
| `docs/fixed/internal/bounded-contexts/dispatch/caller-snapshot.md` | Dispatch BC が ACL 経由で取得する Caller 表現 (送信権限判定に必要な最小情報) | `CallerIdentifier` + Active 状態フラグ + `WebhookSigningSecret` ハッシュ |
| `docs/fixed/internal/bounded-contexts/delivery/caller-snapshot.md` | Delivery BC が ACL 経由で取得する Caller 表現 | `CallerIdentifier` + 通知発信用 `WebhookURL` |

## ディレクトリ構造

```
docs/fixed/internal/bounded-contexts/
├── README.md                           本ファイル (執筆規約)
├── _shared-kernel/                     ADR-010 §10-3 で確定した Shared Kernel 範囲
│   ├── README.md
│   ├── identifier.md
│   ├── instant-and-timeline.md
│   ├── channel.md
│   ├── validation-error.md
│   └── i18n.md
├── dispatch/                           Dispatch BC
│   ├── README.md
│   ├── message-dispatch.md             集約
│   ├── caller-snapshot.md              他 BC ACL 経由の参照モデル
│   ├── template-snapshot.md            他 BC ACL 経由の参照モデル
│   ├── events.md                       Published Language
│   ├── acl.md                          他 BC events → 自 BC モデルへの翻訳
│   └── repositories.md                 EventStore / ReadRepository port
├── delivery/
│   ├── README.md
│   ├── message.md
│   ├── caller-snapshot.md
│   ├── events.md
│   ├── acl.md
│   └── repositories.md
├── caller-management/
│   ├── README.md
│   ├── caller.md
│   ├── events.md
│   ├── acl.md
│   └── repositories.md
├── template-management/
│   ├── README.md
│   ├── template.md
│   ├── events.md
│   └── repositories.md
├── suppression-and-opt-out/
│   ├── README.md
│   ├── suppression-list.md
│   ├── opt-out-list.md
│   ├── caller-snapshot.md
│   ├── events.md
│   ├── acl.md
│   └── repositories.md
└── webhook-ingestion/
    ├── README.md
    ├── email-webhook-payload.md        外部プロバイダ payload 仕様
    ├── sms-webhook-payload.md          外部プロバイダ payload 仕様
    ├── normalized-events.md            内部正規化 events (Published Language)
    └── acl.md                          外部プロバイダ payload → 内部 events 翻訳
```

## ファイル分割ルール

既存 `docs/fixed/internal/domains/` の分割粒度 (集約・概念ベース、1 ファイル 1 概念) を本ディレクトリでも踏襲する。

| ファイル種別 | 含めるもの | 含めないもの |
|---|---|---|
| `{bc}/README.md` | BC の責務、含む集約一覧、対応 UC、対応 ADR-009 サービス、対応 Subscriber、関連ドキュメントへのリンク | 集約の詳細仕様 (個別ファイルへ振る) |
| `{bc}/{aggregate-name}.md` | 集約 1 つの状態・コマンド・イベント・不変条件・関連 VO | 他集約の仕様 (別ファイルへ振る) |
| `{bc}/{snapshot-name}-snapshot.md` | 他 BC から ACL 経由で取得する参照モデル (snapshot) | snapshot 元の集約自体の責務 (送信側 BC の集約ファイルが担当) |
| `{bc}/events.md` | 自 BC が公開する DomainEvent 一覧と JSON envelope schema (Published Language) | 他 BC の events (受信は acl.md で扱う) |
| `{bc}/acl.md` | 他 BC events を受信し自 BC モデルへ翻訳するルール | 自 BC events の定義 (events.md で扱う) |
| `{bc}/repositories.md` | EventStore / ReadRepository / EventBus の port 定義 | 永続化先の物理仕様 (`docs/fixed/internal/infrastructure/` で扱う) |

## 各ファイルの記述テンプレ

CLAUDE.md「ドメインモデル設計書の記述ルール」を踏襲する。本ディレクトリの設計書も **実装非依存** で記述する。

### 含めるべきもの

- **フィールド表**: フィールド名・論理名・型・保持数・備考の 5 列
  - 「型」列は他の値オブジェクト名 (例: `MessageDispatchIdentifier`)、または `整数` / `文字列` / `真偽値` / `日時` の素朴な日本語語彙
  - 「保持数」列でカーディナリティを `1` / `0..1` / `1..N` / `0..N` と明記
- **不変条件**: フィールド表とカーディナリティで表現できない制約を箇条書きで列挙
- **バリアント表**: 取りうる種別が複数ある値オブジェクトには「以下のいずれかを取る」とした上で variant 表を載せる
- **Decider テーブル**: コマンドごとに「事前条件 / 成功時イベント / 事前条件違反時のエラー値」を列挙
- **振る舞い表**: メソッド名・引数・戻り値・区分 (ファクトリ / コマンド / クエリ / SEF) ・事前条件・事後条件・説明
- **検証失敗の表現**: 戻り値列には成功時の値を記し、失敗ケースは「説明」列または別の不変条件節で記す。エラー値の構造は専用の値オブジェクト (例: `ValidationError`、`CallerDecideError`) として定義し参照する

### 含めてはいけないもの

- 特定の実装言語の構文 (`data Foo = ...`、`type Foo = ...`、`interface Foo {}`、`class Foo`、`newtype` など)
- 抽象的な型システム表記 (`Result<T, E>` / `Either<E, T>` / `Option<T>` / `NonEmpty<T>` / `BoundedText<min, max>` / 型変数 `<T>` 等)
- 型理論・関数型の用語 (sum type / product type / monad / applicative 等)
- ライブラリ名 (`effectful` / `validation` / `aeson` / `fp-ts` 等)
- コンパイラ・ビルドツール設定 (GHC pragma / tsconfig / Cargo feature 等)
- ファイルパス・モジュール構造 (`src/Domain/...` / `Foo.Bar.Baz` 等)
- 具体的なコード断片 (バックティック内の関数呼び出し例も含む)

実装言語・ライブラリ・モジュール構造の判断は ADR (`docs/fixed/external/adr/`) もしくはコード自体に委ねる。

## 既存ドキュメントとの関係

| 既存ディレクトリ | 役割 | BC 設計書との関係 |
|---|---|---|
| `docs/fixed/internal/domains/` | BC 横断の論理モデル (10 ファイル) | **凍結保持**。BC 設計書からリンク参照。論理モデル更新時は影響を受ける BC 設計書を同 PR で更新 |
| `docs/fixed/internal/use-cases/` | UC 仕様 (23 ファイル) | 各 BC README に「対応 UC」として参照を記す |
| `docs/fixed/internal/subscribers/` | Subscriber 共通仕様 (11 ファイル) | 各 BC README に「対応 Subscriber」として参照を記す。他 BC events を購読する Subscriber は受信側 BC の `acl.md` で翻訳ルールを記す |
| `docs/fixed/internal/acl/` | 外部プロバイダ payload 翻訳仕様 (`acl/message/{email|sms|line|push|slack}.md`) | WebhookIngestion BC の `acl.md` および `email-webhook-payload.md` / `sms-webhook-payload.md` の参照ソース |
| `docs/fixed/internal/infrastructure/` | 集約ごとの永続化物理仕様 (Firestore EventStore / ReadModel) | 各 BC の `repositories.md` (port 定義) と対になる adapter 仕様 |

「ACL」という語の指し示す範囲が 2 種類あることに注意:

- **外部 ACL** (`docs/fixed/internal/acl/`): 外部プロバイダ ↔ 内部システムの境界。SendGrid / Plivo / FCM / APNs / LINE / Slack の payload を内部モデルへ翻訳するルール。WebhookIngestion BC が実装責務を持つ。
- **内部 ACL** (`bounded-contexts/{bc}/acl.md`): BC ↔ BC の境界。送信側 BC の `events.md` (Published Language) を受信側 BC のモデルへ翻訳するルール。各 BC が自 BC を受信側として実装責務を持つ。

両者とも DDD の Anti-Corruption Layer パターンだが対象が異なる。本ディレクトリの `acl.md` は **内部 ACL** を扱い、外部 ACL は既存の `docs/fixed/internal/acl/` を参照する。

## BC 跨ぎ参照ルール

ADR-010 §10-4 / §10-5 の依存方向ルールを設計書レベルでも踏襲する。

- 各 BC の `events.md` は自 BC の Published Language を定義する。本ファイルは他 BC から参照されてよい。
- 各 BC の集約ファイル (`{aggregate-name}.md`) は自 BC 内のみで参照される。他 BC が直接参照することは想定しない。
- 他 BC のモデルを自 BC で扱う場合は `{snapshot-name}-snapshot.md` として定義し、ACL 経由で取得する旨を明記する。snapshot は対応する送信側 BC の events からの射影で表現する。
- BC 跨ぎの events 購読は受信側 BC の `acl.md` に翻訳ルールを記す。送信側 BC の events 仕様は `events.md` を一次ソースとし、`acl.md` では送信側 events への参照と射影規則のみ記述する。

## 論理モデル更新時の伝播ルール

`docs/fixed/internal/domains/*.md` の論理モデルを変更する際は、以下を同 PR で行う。

1. 影響を受ける BC を特定する (`docs/reviews/logical-vs-bc-mapping.md` を一次ソースとする。同ファイルは Phase 3-2 で生成)
2. 影響 BC の `bounded-contexts/{bc}/{aggregate}.md` または `{snapshot}-snapshot.md` を更新する
3. 影響 BC の `events.md` 互換性を確認する (互換性破壊がある場合は別 ADR を起票)
4. 影響 BC の購読側 BC の `acl.md` 翻訳ルールを更新する

## 用語規約

CLAUDE.md「ドメインモデル命名規則」と本プロジェクト固有の規則 (`docs/fixed/internal/domains/` で運用中) を本ディレクトリでも踏襲する。

- 識別子の型名は `XXXIdentifier` (例: `CallerIdentifier`)。`XXXId` は使わない。
- 自身を示す識別子のフィールド名は `identifier`。他モデルへの参照は対象モデル名 (例: `LotteryApplication.stock: StockIdentifier`)。
- `Detail` / `Info` のような含意の広い語をモデル命名に使わない。
- 「種別」と「媒体 (チャネル)」を区別する。`Type` / `Kind` の曖昧語を使わず `NotificationChannel` のように意味を明示する。

## 関連 ADR

- ADR-009: Bounded Context ベースのサービス分解 (6 BC の確定)
- ADR-010: モジュール構成・BC ごとモデル独立・サイドカー観測性 (Shared Kernel 範囲 / ACL 配置 / 依存方向ルール)

## 関連ドキュメント

- `../domains/` BC 横断の論理モデル (凍結保持)
- `../use-cases/` UC 仕様
- `../subscribers/` Subscriber 共通仕様
- `../acl/` 外部 ACL (外部プロバイダ payload 翻訳)
- `../infrastructure/` 集約ごとの永続化物理仕様
