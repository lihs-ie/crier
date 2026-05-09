# TemplateManagement BC

# コンテキスト

Caller が所有するメッセージテンプレートの作成・編集・公開・アーカイブを担う Bounded Context。Template は Caller スコープで管理され、Caller 内で `name` により一意。MessageDispatch から `templateBinding` 経由で参照され、本文と変数束縛 (TemplateBindings) で具体的な Message 本文を生成する。

# 含む集約

| 集約 | 責務 | 設計書 |
|---|---|---|
| Template | Draft / Active / Archived のライフサイクル管理、変数定義、束縛検証 | `template.md` |

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| create-template | Caller | NoTemplate → Draft | `../../use-cases/create-template.md` |
| activate-template | Caller | Draft → Active | `../../use-cases/activate-template.md` |
| get-template | Caller | (読み取り) | `../../use-cases/get-template.md` |

# 対応サービス (ADR-013 §13-3、 1 UC = 1 Cloud Run binary)

cabal package `crier-template-management` の executable stanza として 3 deployable binary を提供する (cabal target: `crier-template-management:exe:<binary 名>`)。 本 BC は内部 Subscriber を持たない。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-template-management-uc-create-template` | Caller | HTTP (PSC + IAM) | POST /templates (Draft 作成、 NoTemplate → Draft) | UC: `../../use-cases/create-template.md` |
| `crier-template-management-uc-activate-template` | Caller | HTTP (PSC + IAM) | POST /templates/{id}/activate (Draft → Active) | UC: `../../use-cases/activate-template.md` |
| `crier-template-management-uc-get-template` | Caller | HTTP (PSC + IAM) | GET /templates/{id} (詳細照会、 read-only)。 検索系 UC は `../../use-cases/get-template.md` で扱う | UC: `../../use-cases/get-template.md` |

> **Note**: 旧 ADR-009 §9-7 の `caller-template-api` (4 UC を 1 サービスで host) は ADR-013 §13-3 で 1 UC = 1 binary に分割。 全 3 binary は同一 `crier-template-management.cabal` 内 executable stanza。

# 対応 Subscriber

本 BC は他 BC events を購読しないため、内部 ACL (`acl.md`) を持たない。

本 BC が発行する events は以下の横断 Subscriber が購読する。

- `audit-log-record-subscriber` (横断インフラ層、全 BC events を監査ログに記録)

# Published Language (本 BC が公開する events)

| Event | 発生条件 | 購読側 |
|---|---|---|
| TemplateCreated | Create コマンド成功時 (NoTemplate → Draft、新規作成) | audit-log-record-subscriber |
| TemplateVariableAdded | AddVariable コマンド成功時 (Draft 内で variable 追加) | audit-log-record-subscriber |
| TemplateVariableRemoved | RemoveVariable コマンド成功時 (Draft 内で variable 削除) | audit-log-record-subscriber |
| TemplateVariableUpdated | UpdateVariable コマンド成功時 (Draft 内で variable 更新) | audit-log-record-subscriber |
| TemplateActivated | Activate コマンド成功時 (Draft → Active) | audit-log-record-subscriber |
| TemplateArchived | Archive コマンド成功時 (Active → Archived) | audit-log-record-subscriber |
| TemplateRevertedToDraft | RevertToDraft コマンド成功時 (Active → Draft) | audit-log-record-subscriber |

詳細は `events.md` を参照。ADR-011 §11-5 で `TemplateInitialized` → `TemplateCreated` rename、および TemplateVariable 系 3 variant の Published Language 化を確定。

# 論理モデルとの関係

本 BC の Template 集約は論理モデル (`../../domains/template.md`) と一致する。差分なし。本 BC は論理モデルをそのまま実装し、独自表現は持たない。論理モデル更新時は本 BC の `template.md` を同 PR で更新する。

# 関連 ADR

- ADR-009 (BC 確定、TemplateManagement BC を 6 BC の一つとして識別)
- ADR-010 §10-2 (BC ごとモデル独立。本 BC は論理モデル一致だが、独立 cabal package `crier-template-management-domain` として実装)

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

- `Identifier` (TemplateIdentifier の基底、`../_shared-kernel/identifier.md`)
- `Instant` / `Timeline` (`../_shared-kernel/instant-and-timeline.md`)
- `Channel` (Template の対応チャネルを表現、`../_shared-kernel/channel.md`)
- `ValidationError` (入力検証、`../_shared-kernel/validation-error.md`)
- `I18nMap` / `Language` (Template 本文の多言語表現、`../_shared-kernel/i18n.md`)

# ファイル構成

```
template-management/
├── README.md          本ファイル
├── template.md        Template 集約
├── events.md          Published Language
└── repositories.md    EventStore / ReadRepository port
```
