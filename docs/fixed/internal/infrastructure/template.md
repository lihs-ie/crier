# テンプレート

# 対応集約

- テンプレート (Template)

# 利用する永続化ストアプラットフォーム

Firestore (Native mode)

Pure Event Sourcing + CQRS を採用するため、本集約は **EventStore (Write 側)** と **Read Model / projection (Read 側)** の 2 系統を Firestore 上に並置する。両者で同じ document を共有しない。

加えて、`(owner, name)` の Caller スコープ一意制約 (= `findByName(owner, name)` の根拠) を Firestore native の unique index 不在下で実現するため、**TemplateName インデックスコレクション** を Read Model と同じ Firestore 上に補助的に保有する。

# キー設計（キー設計が必要なプラットフォームの場合にのみ記載する）

ADR-001「通知基盤 crier のベースアーキテクチャ」で確定したコレクションパス設計に従う。

## EventStore (Write 側)

```
/aggregates/Template/{templateIdentifier}/events/{seq}
```

- `aggregateType` セグメント: 集約名 `Template` を固定値で使用
- `aggregateId` セグメント: `TemplateIdentifier.value` (ULID 26 文字)
- `seq` セグメント: 0 始まりの append 順序を表す連番。document ID として 19 桁のゼロ埋め整数文字列を使用 (時系列順のクエリで自然順序ソートが可能)
- 楽観的並行制御: `expectedVersion` を events サブコレクションの現在の document 件数と Firestore トランザクション内で照合

## Read Model (Read 側)

```
/templates/{templateIdentifier}
```

- document ID: `TemplateIdentifier.value` (ULID 26 文字)
- 各 TemplateState variant (`Draft` / `Active` / `Archived`) は同一 collection 配下に保存し、`state.phase` フィールドで variant を識別する
- `NoTemplate` は projection が存在しないため Read Model に到達しない (`TemplateCreated` イベントを起点に projection 開始)

## TemplateName インデックス (一意制約用補助コレクション)

```
/templateNameIndex/{compositeKey}
```

- `compositeKey` セグメントの構築規則:
  1. `owner` 部: `CallerIdentifier.value` (ULID 26 文字、固定長)
  2. 区切り: `__` (アンダースコア 2 文字)
  3. `name` 部: `TemplateName.value` をそのまま結合 (TemplateName の正規表現 `^[a-z]([a-z0-9-]*[a-z0-9])?$` により値は英小文字・数字・ハイフンのみで構成され、Firestore document ID 禁止文字 (`/`、先頭 `.`) およびアンダースコアを含まないため escape 不要。`__` 区切り後の残り全体が name 部となるためパースは一意)
- 本 collection の document が「特定 (owner, name) の組がいずれかの Template に紐付いている」事実を表現する
- `Create` コマンドの永続化は Firestore トランザクション内で「index document 作成 (作成不可なら一意制約違反として trap し、`AlreadyExists` 等として呼び出し側に返却) + EventStore append + Read Model upsert」を atomic に実行することで一意性を担保する
- `TemplateReadRepository.findByName` は本 index document を 1 hop 引き、得られた `template` から `/templates/{id}` を 1 hop 引く 2 段読みで実装する
- 終端到達 (`Archived`) 後も index document は削除しない (TemplateName の Caller スコープでの一意性は終端後も維持され、同名 Template の再作成を許可しない)

# 制約

- **ユニーク**: `(owner, name)` の組を Caller スコープで一意とする。`/templateNameIndex/{compositeKey}` collection の document ID 一意性を Firestore トランザクション内で利用して保証する。異なる Caller (owner) 間では同名 Template が共存可能。
- **不変フィールド**: `identifier` および `owner` は `TemplateCreated` イベント以降変更されない。`name` も同様に Create 時点で確定し以降変更されない (現状のドメインに rename コマンドは存在しない)。
- **TemplateFields のトップレベル保持**: `Draft` / `Active` / `Archived` の 3 variant が共通で保持する TemplateFields (identifier / owner / name / variables / content / timeline) は Read Model document のトップレベルに展開する。3 variant とも variant 固有フィールドを持たないため、`state.payload` は常に空のマップとなる。
- **variables 編集の集約側ロック**: `variables` の追加・削除・型変更は `Draft` variant の場合のみ許容される (`Active` / `Archived` は decide 側で機械的に拒否)。永続化層では特別な制約を持たず、ドメイン側の事前条件検証に委ねる。
- **content 内 placeholder と variables の整合**: `content` 内で参照される変数 placeholder は `variables` の宣言と整合する必要があるが、これはドメイン側の不変条件として担保される (永続化層では検証しない)。
- **timeline の伝播**: `timeline.createdAt` は `TemplateCreated` 時点の値を維持し、それ以降のイベントでは `timeline.updatedAt` のみが更新される。

# マッピング

集約のドメインモデル表現と永続化ストア上の値のマッピング表を記載する。

EventStore 側はイベント列のマッピング、Read Model 側は集約スナップショットのマッピング、index 側は一意制約用 document のマッピングを並置する。共通部品 (`state.phase` + `state.payload` / `variable` (TemplateVariable) / `literal` (TemplateVariableLiteral) / `content` (Content variant) / `Timeline`) は末尾の「共通サブマッピング」節で 1 度だけ定義し、本表からそこを参照する。

## EventStore マッピング

events サブコレクション配下の 1 document = 1 TemplateEvent。集約のスナップショット保存は行わず、`load` 時に全 events を `evolve` で復元する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (シーケンス番号) | seq | 整数 | document ID。0 始まりの append 順序 |
| (集約バージョン) | version | 整数 | append 完了後の集約バージョン (= seq + 1) |
| TemplateEvent variant 名 | type | 文字列 | `TemplateCreated` / `TemplateActivated` / `TemplateArchived` / `TemplateRevertedToDraft` / `TemplateVariableAdded` / `TemplateVariableRemoved` / `TemplateVariableUpdated` |
| イベント発生時刻 | occurredAt | タイムスタンプ | Firestore 標準のタイムスタンプ |
| イベント本体 | payload | マップ | variant ごとに保持フィールドが異なる。次表参照 |

`payload` の内訳 (event type ごとの保持フィールド):

| event type | payload 配下のフィールド | 備考 |
| - | - | - |
| TemplateCreated | owner、name、content (共通サブマッピング §content)、variables (共通サブマッピング §variable の配列) | |
| TemplateActivated | (空) | |
| TemplateArchived | (空) | |
| TemplateRevertedToDraft | (空) | |
| TemplateVariableAdded | variable (共通サブマッピング §variable) | |
| TemplateVariableRemoved | name | 文字列 |
| TemplateVariableUpdated | variable (共通サブマッピング §variable) | |

## Read Model マッピング

`/templates/{templateIdentifier}` 配下に集約スナップショットを保存する。`state.phase` で variant を識別する。TemplateFields は全 variant 共通のためトップレベルに展開する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| identifier.value | (document ID) | 文字列 | ULID。document ID として直接使用 |
| owner.value | owner | 文字列 | CallerIdentifier.value (ULID) |
| name.value | name | 文字列 | TemplateName.value |
| variables | variables | 配列 | 0..N。各要素は共通サブマッピング §variable のスキーマ。要素順は `TemplateVariableAdded` / `TemplateVariableUpdated` / `TemplateVariableRemoved` の evolve 後の順序を保持 |
| content | content | マップ | 共通サブマッピング §content 参照 |
| state | state | マップ | 共通サブマッピング §state.phase + state.payload 参照 |
| timeline | timeline | マップ | 共通サブマッピング §Timeline 参照 |

> 注: `variables` の件数は通常数件〜数十件に収まり、Firestore の document size 1 MiB 上限内で十分扱える。subcollection 化は行わない。

## TemplateName インデックス マッピング

`/templateNameIndex/{compositeKey}` 配下の 1 document = 「特定 (owner, name) の組がいずれかの Template に紐付いている」事実。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| (owner, name) の組 | (document ID) | 文字列 | キー設計 §TemplateName インデックスの構築規則に従う |
| owner.value | owner | 文字列 | CallerIdentifier.value (ULID)。document ID と冗長だが、document ID から復元するコストを回避するため両保持する |
| name.value | name | 文字列 | TemplateName.value。同上の理由で両保持 |
| identifier.value | template | 文字列 | 紐付く TemplateIdentifier.value (ULID) |
| timeline.createdAt | linkedAt | タイムスタンプ | `TemplateCreated` イベントの occurredAt |

## 共通サブマッピング

variant 横断で共通に使用する部品を以下に定義する。EventStore 側 payload と Read Model 側の双方から参照する。

### state (`state.phase` + `state.payload`)

TemplateState を tagged document 形式で保存する。`phase` で variant を識別する。Template の 3 variant (`Draft` / `Active` / `Archived`) はいずれも variant 固有フィールドを持たず TemplateFields のみで構成されるため、`state.payload` は常に空マップとなる。それでも他コンテキスト (Caller / Message / MessageDispatch) と表現を揃えるため、`state` フィールドは tagged document 形式を保つ。

`state.phase` の取りうる値:

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| state (variant 識別子) | state.phase | 文字列 | TemplateStatePhase 物理名のいずれか (`Draft` / `Active` / `Archived`)。`NoTemplate` は Read Model に到達しない |
| state (variant payload) | state.payload | マップ | 常に空マップ。Template の 3 variant に variant 固有フィールドが存在しないため |

### variable (TemplateVariable)

TemplateVariable を tagged map 形式で保存する。`kind` で variant を識別する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| variable (variant 識別子) | kind | 文字列 | `Required` または `Optional` |
| variable.name | name | 文字列 | 1〜64 文字、英字始まりの英数字・アンダースコア |
| variable.variableType | variableType | 文字列 | TemplateVariableType 物理名 (`String` / `Number` / `Boolean` / `DateTime`) |
| Optional.defaultValue (Optional 時のみ) | defaultValue | マップ | 共通サブマッピング §literal を準用。`Required` 時は本フィールド自体を持たない |

### literal (TemplateVariableLiteral)

TemplateVariableLiteral を tagged map 形式で保存する。`type` で variant を識別し、`value` に variant 固有の値を入れる。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| literal (variant 識別子) | type | 文字列 | `String` / `Number` / `Boolean` / `DateTime`。対応する TemplateVariableType の物理名と一致 |
| StringLiteral.value | value | 文字列 | `type = String` 時 |
| NumberLiteral.value | value | 数値 | `type = Number` 時。Firestore native の数値型 (整数/浮動小数点) |
| BooleanLiteral.value | value | 真偽値 | `type = Boolean` 時 |
| DateTimeLiteral.value | value | タイムスタンプ | `type = DateTime` 時。Firestore 標準のタイムスタンプ (UTC) |

### content (Content variant)

Content を tagged map 形式で保存する。`channel` で variant を識別し、各 channel の固有フィールドを入れ子で保持する。Message infrastructure (`message.md`) の Read Model 側マッピングと同一スキーマを用いる。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| content (channel 識別) | content.channel | 文字列 | `Email` / `SMS` / `PushFCM` / `PushAPNs` / `LINE` / `Slack` |
| EmailContent.subject | content.subject | 文字列 | `channel = Email` 時 |
| EmailContent.htmlBody | content.htmlBody | 文字列 | `channel = Email` 時、0..1 |
| EmailContent.plainBody | content.plainBody | 文字列 | `channel = Email` 時、0..1 |
| EmailContent.preheader | content.preheader | 文字列 | `channel = Email` 時、0..1 |
| SMSContent.body | content.body | 文字列 | `channel = SMS` 時 |
| PushContent.title | content.title | 文字列 | `channel = PushFCM` / `PushAPNs` 時 |
| PushContent.body | content.body | 文字列 | `channel = PushFCM` / `PushAPNs` 時 |
| PushContent.imageURL | content.imageURL | 文字列 | `channel = PushFCM` / `PushAPNs` 時、0..1 |
| PushContent.iconURL | content.iconURL | 文字列 | `channel = PushFCM` / `PushAPNs` 時、0..1 |
| PushContent.clickAction | content.clickAction | 文字列 | `channel = PushFCM` / `PushAPNs` 時、0..1 |
| LineContent.text | content.text | 文字列 | `channel = LINE` 時 |
| SlackContent.text | content.text | 文字列 | `channel = Slack` 時 |

> 注: Template の content には placeholder (例: `{{ userName }}`) を含む文字列がそのまま保存される。レンダリング時に Domain Service `MessageRenderer` が `TemplateBindings` を用いて解決する (永続化層は raw 文字列として透過に保存する)。

### Timeline

集約フィールド `timeline` を以下の形でマップとして保存する。

| 集約のフィールド | 永続化ストア上の保存形態 | 永続化ストア上の型 | 備考 |
| - | - | - | - |
| timeline.createdAt | timeline.createdAt | タイムスタンプ | Firestore 標準のタイムスタンプ。`TemplateCreated` 発生時刻で確定し以降変更されない |
| timeline.updatedAt | timeline.updatedAt | タイムスタンプ | Firestore 標準のタイムスタンプ。最後に evolve された TemplateEvent の occurredAt |

# 変更履歴

設計に修正が行われた時以下の情報を記載する

- 著者: lihs
- 最終更新: 2026 年 5 月 8 日
- 変更点: 初版作成 (Template 集約の EventStore / Read Model / TemplateName index の 3 系統マッピングを定義)
