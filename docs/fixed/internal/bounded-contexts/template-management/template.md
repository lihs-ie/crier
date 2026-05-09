# テンプレート (Template)

# コンテキスト

- TemplateManagement BC が所有する集約
- Caller スコープで管理 (Caller × name で一意)
- ライフサイクル: NoTemplate → Draft → Active → Archived (一部経路で Active → Draft)
- MessageDispatch から `templateBinding` 経由で参照される (Dispatch BC からの読み取りは ACL 経由でなく `TemplateReadRepository.find` を直接利用、ADR-009 §9-7 の `dispatch-validation-expansion-service` で実装)

# 集約

## Template

論理モデル (`../../domains/template.md` §テンプレート) と完全一致する。本 BC では論理モデルの仕様をそのまま実装する。

主要構成 (詳細は論理モデル参照):

- 共通フィールド (TemplateFields): `identifier` / `owner` (CallerIdentifier) / `name` / `channel` / `body` (I18nMap) / `variables` / `timeline` 等
- 状態 (TemplateState): NoTemplate / Draft / Active / Archived の 4 variant
- Decider: Create / AddVariable / RemoveVariable / UpdateVariable / Activate / Archive / RevertToDraft (論理モデル `../../domains/template.md` §コマンド と一致、ADR-011 §11-5)
- 不変条件: name は Caller 内で一意 / variables の duplicate は禁止 / body の I18nMap は少なくとも 1 言語 / Active 中は破壊的更新不可

> 注: Template 集約の `channel: Channel` フィールドは 1 件必須 (`Caller` スコープ内で 1 Template = 1 Channel 前提) として、Template 全体の対応チャネルを示す。Dispatch BC の `template-snapshot.md` は本フィールドを ACL 経由でそのまま継承する (ADR-009 §9-7 / ADR-010 §10-3 / ADR-011 §11-3 と整合した位置付け)。本 BC 設計書の TemplateFields 表記と Dispatch BC `template-snapshot.md` の TemplateSnapshot.channel が一致する関係。論理モデル `../../domains/template.md` §共通フィールド (TemplateFields) には channel フィールドが明示されていない (`docs/reviews/logical-vs-bc-mapping.md` §6 参照) が、本 BC は Caller スコープでの Channel 単一性を前提として channel を独立フィールド化する。

# 値オブジェクト

論理モデル (`../../domains/template.md` §値オブジェクト) で定義された以下を本 BC で使用する。

| 値オブジェクト | 役割 | 一次ソース |
|---|---|---|
| TemplateIdentifier | Template の識別子 (Shared Kernel の Identifier 基底に従う) | `../../domains/template.md` §テンプレート識別子 |
| TemplateName | Caller 内一意のテンプレート名 | `../../domains/template.md` §テンプレート名 |
| TemplateStatePhase | 状態遷移フェーズ enum | `../../domains/template.md` §テンプレート状態フェーズ |
| TemplateVariable (Required / Optional) | 変数定義 | `../../domains/template.md` §テンプレート変数 |
| TemplateVariableType (String / Number / Boolean / DateTime) | 変数の型 | `../../domains/template.md` §テンプレート変数型 |
| TemplateVariableLiteral | 変数のリテラル値 | `../../domains/template.md` §テンプレート変数リテラル |
| TemplateVariableValue | 変数の実体値 (Required は必須、Optional は 0..1) | `../../domains/template.md` §テンプレート変数値 |
| TemplateBindings | 変数 → 値の写像 | `../../domains/template.md` §テンプレート束縛 |
| Criteria | 検索条件 | `../../domains/template.md` §検索条件 |
| TemplateDecideError | Decider のエラー値 (BC ごと独自定義、Shared Kernel に含めない) | `../../domains/template.md` §decide エラー |

# Decider

論理モデル (`../../domains/template.md` §Decider) を参照する。コマンド・成功時イベント・事前条件違反エラーの対応は論理モデルが一次ソース。

主要コマンドと発行 events (論理モデル `../../domains/template.md` §Decider と一致、ADR-011 §11-5):

| コマンド | 成功時イベント | 事前条件違反 |
|---|---|---|
| Create | TemplateCreated | NoTemplate 以外なら AlreadyExists、ValidationError (TemplateName 重複は本 BC のリポジトリ層で検出) |
| AddVariable | TemplateVariableAdded | Draft 以外なら InvalidStateForCommand、name 既存なら DuplicateVariable |
| RemoveVariable | TemplateVariableRemoved | Draft 以外なら InvalidStateForCommand、name 未宣言なら UnknownVariable |
| UpdateVariable | TemplateVariableUpdated | Draft 以外なら InvalidStateForCommand、name 未宣言なら UnknownVariable |
| Activate | TemplateActivated | 状態が Draft 以外なら InvalidStateForCommand、Body / variables の整合性違反 |
| Archive | TemplateArchived | 状態が Active 以外なら InvalidStateForCommand |
| RevertToDraft | TemplateRevertedToDraft | 状態が Active 以外なら InvalidStateForCommand |

events の Published Language schema は `events.md` を参照。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| TemplateIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline フィールド | `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| channel フィールド | `Channel` (`../_shared-kernel/channel.md`) |
| 入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |
| body フィールド | `I18nMap` (`../_shared-kernel/i18n.md`) |

# 関連

- 論理モデル: `../../domains/template.md` (一次ソース)
- ADR-009 §9-7: `caller-template-api` のサービス定義
- ADR-010 §10-2: BC ごとモデル独立 (本 BC は論理モデル一致)
