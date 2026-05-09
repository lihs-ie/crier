# コンテキスト

- テンプレート

# 集約

## テンプレート (Template)

メッセージのテンプレートを表す集約。

集約の状態は `TemplateState` という値オブジェクトで、ライフサイクル各段階を variant として表現する。各 variant が固有のフィールド組を保持することで「`Active` 状態なのに変数を変更できる」のような illegal state を構造的に排除する。

### 共通フィールド (TemplateFields)

state の各 variant が共通で保持するフィールド。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | TemplateIdentifier | 1 | |
| owner | 所有者 | CallerIdentifier | 1 | Caller スコープでの所有者 |
| name | 名前 | TemplateName | 1 | semantic な参照キー (Caller 内で一意) |
| variables | 変数 | TemplateVariable | 0..N | コンテンツ内で参照可能な変数の宣言 |
| content | コンテンツ | Content | 1 | |
| timeline | タイムライン | Timeline | 1 | |

### 状態 (TemplateState)

TemplateState はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 編集可 | 配信可 | 備考 |
| - | - | - | - | - | - |
| NoTemplate | - | | - | - | 集約イベント未発生 (`initialState`) |
| Draft | fields: TemplateFields | | ✓ | | 編集中 |
| Active | fields: TemplateFields | | | ✓ | 公開中 |
| Archived | fields: TemplateFields | ✓ | | | アーカイブ |

### 不変条件

- `variables` 内に同一の変数名 (`TemplateVariable.name`) が 2 つ以上存在してはならない
- `content` 内で参照される変数 (placeholder) は、すべて `variables` で宣言されていなければならない
- `Active` / `Archived` variant では `variables` の追加・削除・型変更は不可 (state 遷移と decide 事前条件で機械的に拒否)

### Decider

Template 集約は **Decider パターン** で表現される。`decide` (コマンドからイベントを決定) と `evolve` (イベントで状態を更新) の 2 つの純粋関数で構成され、**Pure Event Sourcing** で永続化される。

#### コマンド (TemplateCommand)

| variant | 引数 | 意味 |
| - | - | - |
| Create | identifier: TemplateIdentifier, owner: CallerIdentifier, name: TemplateName, content: Content, variables: TemplateVariable (0..N) | 新規作成 |
| Activate | - | 公開 (Draft → Active) |
| Archive | - | アーカイブ (Active → Archived) |
| RevertToDraft | - | 編集状態へ戻す (Active → Draft) |
| AddVariable | variable: TemplateVariable | 変数宣言を追加 |
| RemoveVariable | name: 文字列 | 変数宣言を削除 |
| UpdateVariable | variable: TemplateVariable | 変数宣言を更新 |

#### イベント (TemplateEvent)

`events.md` の `TemplateEvent` を参照。

#### decide

`decide` は受け取った TemplateCommand と現在の TemplateState から発生すべき TemplateEvent のリストを決定する純粋関数。事前条件を満たさないコマンドが渡された場合は `TemplateDecideError` を返す。

| コマンド | 事前条件 (state) | 成功時イベント | 事前条件違反時 |
| - | - | - | - |
| Create(identifier, owner, name, content, variables) | NoTemplate | TemplateCreated(owner, name, content, variables) | AlreadyExists |
| Activate | Draft | TemplateActivated | InvalidStateForCommand |
| Archive | Active | TemplateArchived | InvalidStateForCommand |
| RevertToDraft | Active | TemplateRevertedToDraft | InvalidStateForCommand |
| AddVariable(variable) | Draft かつ variable.name が未宣言 | TemplateVariableAdded(variable) | name 既存なら DuplicateVariable、Draft 以外なら InvalidStateForCommand |
| RemoveVariable(name) | Draft かつ name が宣言済み | TemplateVariableRemoved(name) | name 未宣言なら UnknownVariable、Draft 以外なら InvalidStateForCommand |
| UpdateVariable(variable) | Draft かつ variable.name が宣言済み | TemplateVariableUpdated(variable) | name 未宣言なら UnknownVariable、Draft 以外なら InvalidStateForCommand |

#### evolve

`evolve` は TemplateState とイベントから次の TemplateState を決定する純粋関数。失敗ケースは持たない。

| イベント | state 遷移 |
| - | - |
| TemplateCreated(owner, name, content, variables) | NoTemplate → Draft(fields = TemplateFields { ... }) |
| TemplateActivated | Draft(f) → Active(f) |
| TemplateArchived | Active(f) → Archived(f) |
| TemplateRevertedToDraft | Active(f) → Draft(f) |
| TemplateVariableAdded(variable) | Draft(f) → Draft(f に variable を variables に追加) |
| TemplateVariableRemoved(name) | Draft(f) → Draft(f から name の variable を除外) |
| TemplateVariableUpdated(variable) | Draft(f) → Draft(f の同名 variable を置換) |

すべての evolve は対象 variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoTemplate`。`TemplateCreated` イベントが evolve されるまでこの値。

#### isTerminal

`Archived` variant のとき true。`Active` は `RevertToDraft` で `Draft` に戻せるため終端ではない。

#### State Query (補助)

`TemplateState` 上で副作用なしに参照できる query。`NoTemplate` のとき各クエリは未指定扱いの値を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canBeUsedForDispatch | - | 真偽値 | クエリ | `Active` variant のみ true |
| canBeEdited | - | 真偽値 | クエリ | `Draft` variant のみ true |
| fields | - | TemplateFields | 0..1 を返すクエリ | `Draft` / `Active` / `Archived` 各 variant の共通フィールド。`NoTemplate` のとき未指定 |
| hasVariable | name: 文字列 | 真偽値 | クエリ | 当該変数名が宣言されているか |
| findVariable | name: 文字列 | TemplateVariable | 0..1 を返すクエリ | 変数を name で検索 |
| requiredVariables | - | TemplateVariable | 0..N を返すクエリ | `Required` variant の変数集合 |
| validateBindings | values: TemplateVariableValue (0..N) | TemplateBindings | クエリ | 必須充足・name 整合・型整合の検証。違反時は ValidationError のリスト (1..N) を返す。エラーは累積する |

> 注: Template + values → Content のレンダリングは Domain Service `MessageRenderer` の責務 (本ドキュメント範囲外)。Template は変数宣言と検証までを担う。

# 値オブジェクト

## テンプレート識別子 (TemplateIdentifier)

テンプレートを一意に識別する値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | ULID | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | TemplateIdentifier | ファクトリ | - | - | 新規 ULID で生成 (失敗しない) |
| from | value: 文字列 | TemplateIdentifier | ファクトリ | - | - | ULID 形式検証付き。違反時は ValidationError を返す |
| equals | other: TemplateIdentifier | 真偽値 | クエリ | - | - | 値の同一性 |

## テンプレート名 (TemplateName)

開発者がコードからテンプレートを semantic に参照するためのキー。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

### 不変条件

- 値は 1 文字以上 100 文字以下
- 値は小文字英字 (`a`〜`z`)、数字 (`0`〜`9`)、ハイフン (`-`) のみで構成 (正規表現: `^[a-z]([a-z0-9-]*[a-z0-9])?$`)
- 値は英字で始まる (ハイフン・数字始まりは不可)
- 値の末尾はハイフンで終わらない
- 連続するハイフン (`--`) を含まない
- 同一 Caller (owner) 内で同一値のテンプレートは 1 つのみ存在しうる (Caller スコープの一意制約。異なる Caller 間では同名テンプレートが共存可能)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | TemplateName | ファクトリ | - | - | 命名規則検証付き。違反時は ValidationError を返す |
| equals | other: TemplateName | 真偽値 | クエリ | - | - | 値の同一性 |

## テンプレート状態フェーズ (TemplateStatePhase)

`TemplateState` の variant 名を識別する軽量 enum。検索条件・ログ・状態の文字列化など、フィールドを伴わない参照に用いる。

以下のいずれかを取る:

| 物理名 | 論理名 | 終端 | 備考 |
| - | - | - | - |
| Draft | 編集中 | | 配信不可 |
| Active | 公開中 | | 配信可 |
| Archived | アーカイブ | ✓ | 新規配信不可、履歴参照のみ可 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| canPublish | - | 真偽値 | クエリ | Draft → Active が許容されるか (= Draft のみ true) |
| canEdit | - | 真偽値 | クエリ | 変数の追加・削除・型変更が許容されるか (= Draft のみ true) |
| canDispatch | - | 真偽値 | クエリ | 配信に使えるか (= Active のみ true) |

## テンプレート変数 (TemplateVariable)

テンプレートのコンテンツ内で参照可能な変数の宣言。「必須かどうか」と「既定値の有無」を variant で表現することで「必須なのに既定値がある」のような illegal state を排除する。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| Required | name: 文字列, variableType: TemplateVariableType | 必須変数。レンダリング時に値が必須 |
| Optional | name: 文字列, variableType: TemplateVariableType, defaultValue: TemplateVariableLiteral | 任意変数。値未指定時は defaultValue を使用 |

### 不変条件 (両 variant 共通)

- 変数名は 1 文字以上 64 文字以下
- 変数名は英字 (`A`〜`Z`、`a`〜`z`) で始まり、英数字およびアンダースコア (`_`) のみで構成 (正規表現: `^[A-Za-z][A-Za-z0-9_]*$`)
- `Optional.defaultValue` は variant の `variableType` と一致する種別であること

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| name | - | 文字列 | クエリ | - | - | variant の name フィールドを返す |
| variableType | - | TemplateVariableType | クエリ | - | - | variant の variableType フィールドを返す |
| isRequired | - | 真偽値 | クエリ | - | - | `Required` variant のとき true |
| accepts | literal: TemplateVariableLiteral | 真偽値 | クエリ | - | - | literal が variant の variableType と一致するか |
| effectiveValue | provided: TemplateVariableLiteral (0..1) | TemplateVariableLiteral | 0..1 を返すクエリ | - | - | `Optional` variant かつ provided が未指定なら defaultValue。`Required` variant かつ provided が未指定なら未指定 (呼び出し側で検証エラー扱い) |

## テンプレート変数型 (TemplateVariableType)

テンプレート変数が取りうる値の型を表す値。

以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| String | 文字列 | |
| Number | 数値 | 整数および浮動小数点 |
| Boolean | 真偽値 | `true` / `false` |
| DateTime | 日時 | UTC |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| matches | literal: TemplateVariableLiteral | 真偽値 | クエリ | literal が当該型と一致する variant か |

## テンプレート変数リテラル (TemplateVariableLiteral)

テンプレート変数に与える値を `TemplateVariableType` と 1:1 で対応する variant として表現する値。文字列で型を表現する場合に発生する「Number 型なのに parse 不能な文字列」状態を構造的に排除する。

以下のいずれかを取る:

| variant | 引数 | 対応する TemplateVariableType |
| - | - | - |
| StringLiteral | value: 文字列 | String |
| NumberLiteral | value: 数値 | Number |
| BooleanLiteral | value: 真偽値 | Boolean |
| DateTimeLiteral | value: Instant | DateTime |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| variableType | - | TemplateVariableType | クエリ | 対応する型を返す |
| equals | other: TemplateVariableLiteral | 真偽値 | クエリ | variant と値の同一性 |

## テンプレート変数値 (TemplateVariableValue)

テンプレートをレンダリングする際に変数に与える値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| name | 変数名 | 文字列 | 1 | テンプレートで宣言された `TemplateVariable.name` と一致 |
| literal | リテラル | TemplateVariableLiteral | 1 | |

### 不変条件

- `name` の形式は `TemplateVariable.name` と同じ (1〜64 文字、英字始まりの英数字・アンダースコア)
- `name` は参照先テンプレートが宣言する `TemplateVariable` のいずれかの `name` と一致 (クロス検証は `Template.validateBindings` の責務)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | name: 文字列, literal: TemplateVariableLiteral | TemplateVariableValue | ファクトリ | - | - | name 形式検証付き。違反時は ValidationError を返す |
| equals | other: TemplateVariableValue | 真偽値 | クエリ | - | - | name と literal の同一性 |

## テンプレート束縛 (TemplateBindings)

`Template.validateBindings` が成功時に返す、検証済みの変数束縛の集合。Template の variables 宣言と TemplateVariableValue の対応が完結していることをこの型が保証する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| template | 参照テンプレート | TemplateIdentifier | 1 | |
| values | 変数値 | TemplateVariableValue | 0..N | 必須変数を全て含み、未宣言変数を含まない |

### 不変条件

- `values` 内の各 `TemplateVariableValue.name` は対応する Template の `TemplateVariable.name` のいずれかと一致
- 必須変数 (`TemplateVariable.Required`) はすべて `values` に含まれる
- `values` の各 literal は対応する `TemplateVariable.variableType` と一致する variant
- `values` 内に同一 name は 2 つ以上存在しない

> 注: 上記不変条件は構築時 (`Template.validateBindings`) によって担保される。`TemplateBindings` を保持している時点でこれらは満たされていることが保証される。

## 検索条件 (Criteria)

`TemplateReadRepository.search` の引数として用いる検索条件。
指定されないフィールドはフィルタなし扱い。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| owner | 所有者 | CallerIdentifier | 0..1 | Caller スコープで絞る (Caller 自身の Template に限定するときに必須) |
| phase | 状態フェーズ | TemplateStatePhase | 0..N | 指定状態のいずれかに該当する Template を絞る |
| namePrefix | 名前プレフィックス | 文字列 | 0..1 | TemplateName が指定プレフィックスで始まる |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 不変条件

- `limit` が指定される場合、1 以上
- `offset` が指定される場合、0 以上
- `namePrefix` が指定される場合、1〜100 文字 (TemplateName の長さ上限内)
- `phase` のリストは空でない (指定する場合、最低 1 件)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| empty | - | Criteria | ファクトリ | - | - | 全フィールドが未指定の Criteria |
| isEmpty | - | 真偽値 | クエリ | - | - | 全フィールドが未指定か |

## decide エラー (TemplateDecideError)

`Template.decide` が事前条件違反で失敗した際に返すエラー。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | currentPhase: TemplateStatePhase, command: TemplateCommand | 現状態でこのコマンドは適用不能 |
| AlreadyExists | - | NoTemplate 以外で Create を要求 |
| DuplicateVariable | name: 文字列 | AddVariable で既存名を指定 |
| UnknownVariable | name: 文字列 | RemoveVariable / UpdateVariable で未宣言名を指定 |

# 仕様 (Specification)

本コンテキストでは Specification は使用しない (Template の状態判定は `TemplateStatePhase` の各クエリと state variant のパターン分岐で完結する)。
