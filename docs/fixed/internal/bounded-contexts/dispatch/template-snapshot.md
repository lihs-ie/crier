# Template Snapshot (Dispatch BC 用)

# コンテキスト

- TemplateManagement BC が所有する Template 集約のうち、Dispatch BC が template-binding 検証に必要とする最小情報の射影
- ADR-010 §10-2 に従い、本 BC は TemplateManagement BC の `crier-template-management-domain` を直接参照しない。`crier-template-management-events` を `crier-dispatch-acl` で受信し、本 BC 内のモデルへ翻訳する
- 本 snapshot は権威集約ではない。状態の唯一の真実 (source of truth) は TemplateManagement BC の Template 集約であり、本 snapshot は Read Model として eventual consistency で更新される

# 用途

- 受領時の `DispatchPayload.TemplateBound` の検証 (`message-dispatch` UC ステップ 4)
  - Template が Active であること
  - 必須変数すべてに対応する `values` が指定されていること
  - `values` のチャネル整合性 (intendedAddresses のチャネルと Template の channel が一致)
- 検証フェーズでの再検証 (`validate-dispatch` UC ステップ 8)

論理モデル (`../../domains/template.md`) のフル集約のうち、`body` (本文 I18nMap) / `timeline` / Draft 履歴 等は本 snapshot では保持しない。Dispatch BC は本文レンダリング自体を行わず、変数定義 (variables) と channel の整合性検証だけが必要なため、最小情報のみを保持する。

# 構造

## TemplateSnapshot

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | テンプレート識別子 | TemplateIdentifier | 1 | Shared Kernel の `Identifier` 基底に従う |
| isActive | 公開状態判定 | 真偽値 | 1 | TemplateManagement BC の `TemplateState` が `Active` のときのみ true。Draft / Archived は false |
| channel | チャネル | Channel | 1 | テンプレートが対応するチャネル。TemplateManagement BC の Template 集約の `channel` フィールド (`../template-management/template.md` §集約 主要構成参照) を ACL 経由でそのまま継承する。`DispatchPayload.TemplateBound` を持つ MessageDispatch の `intendedAddresses` のチャネルと一致しなければならない (ADR-009 §9-7 / ADR-010 §10-3 / ADR-011 §11-3 と整合した位置付け) |
| variables | 変数定義 | TemplateVariableSnapshot | 0..N | binding 検証用の変数仕様 |

## TemplateVariableSnapshot

`TemplateVariable` のうち binding 検証に必要な最小情報を保持する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| name | 変数名 | 文字列 | 1 | テンプレート内一意 |
| variableType | 変数の型 | TemplateVariableType | 1 | String / Number / Boolean / DateTime のいずれか |
| isRequired | 必須かどうか | 真偽値 | 1 | true なら binding 時に値の指定が必須 |

## 不変条件

- `isActive = true` の Template のみ MessageDispatch が `TemplateBound` で参照可能 (`message-dispatch` UC ステップ 4、`validate-dispatch` UC ステップ 8)
- `variables` 内に同一 `name` が 2 つ以上存在しない
- `DispatchPayload.TemplateBound.values` の各 `name` は `variables[*].name` のいずれかと一致する
- `variables[*].isRequired = true` のすべてに対応する `values` が `DispatchPayload.TemplateBound.values` に存在する

## 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| canBeBound | - | 真偽値 | クエリ | - | - | `isActive = true` を返す。受領時の Template 利用可否判定 |
| validateBindings | values: TemplateVariableValue (0..N) | 真偽値 | クエリ | - | - | `isActive = true` かつ values が `variables` の必須変数を全件充足し、かつ name が variables のいずれかと一致することを判定する。違反時は ValidationError を返す (CLAUDE.md ルールに従い、戻り値型は本 BC の検証エラー値オブジェクトで表現) |
| validateChannel | addresses: Address (1..N) | 真偽値 | クエリ | - | - | `addresses` の全件のチャネルが本 snapshot の `channel` と一致するかを判定する |
| equals | other: TemplateSnapshot | 真偽値 | クエリ | - | - | identifier の同一性 |

# 元 events からの射影規則

TemplateManagement BC が公開する `crier-template-management-events` から本 snapshot を構築する射影は受信側 ACL (`acl.md`) で定義する。射影規則の概要:

| 元イベント (TemplateManagement BC) | snapshot への効果 |
|---|---|
| TemplateInitialized | snapshot 新規生成 (isActive = false、channel と初期 variables を設定) |
| TemplateActivated | isActive = true に更新 |
| TemplateArchived | isActive = false に更新 |
| TemplateRevertedToDraft | isActive = false に更新 |
| TemplateVariableAdded (論理モデル `events.md` 参照) | variables に variable を追加 |
| TemplateVariableRemoved | variables から該当 name の variable を削除 |
| TemplateVariableUpdated | variables の該当 name の variable を更新 |

> 注: 本 BC は body (I18nMap) を保持しない。Template の本文レンダリング責務は `expand-dispatch` UC のステップ 6 が「content 生成ロジック (別 doc)」に委譲しており、本 BC が変数の literal を Template の body に bind する処理自体は行わない (展開時に Template body を取り直す形で Application Service が実行する)。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| channel フィールド | `Channel` (`../_shared-kernel/channel.md`) |
| validateBindings の検証エラー | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 永続化

TemplateSnapshot は Read Model として実装される。Read Model の物理仕様は `../../infrastructure/` 配下で別途定義する。

本 BC の Application Service は本 snapshot を以下のいずれかの経路で取得する。

- (推奨) Dispatch BC 内 Read Repository (例: 仮称 `TemplateSnapshotReadRepository.find(TemplateIdentifier)`) で取得
- (代替) TemplateManagement BC の `TemplateReadRepository.find` を直接呼び、本 BC 内で snapshot へ縮約する。`message-dispatch` UC のステップ 4 (`TemplateReadRepository.find(template)`) は文面上 TemplateManagement BC の port 名を呼び出しているが、ADR-010 §10-5 の依存方向に従い実装層では Dispatch BC が独自の port を経由する形が望ましい

実装時の選択は ADR-010 §10-5 の依存方向ルールを満たす範囲で決定する。

# 関連

- 論理モデル (権威集約): `../../domains/template.md`
- 元 events: `../template-management/events.md` (TemplateManagement BC が公開する Published Language)
- ACL 翻訳ルール: `acl.md` (本 BC の内部 ACL)
- ADR-010 §10-2: BC ごとモデル独立 (snapshot は本 BC が独自に保持する Template の射影)
- ADR-010 §10-4: Published Language + 受信 BC ACL
