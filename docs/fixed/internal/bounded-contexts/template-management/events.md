# Events (Published Language)

# コンテキスト

- TemplateManagement BC が公開する DomainEvent の仕様
- 他 BC および横断 Subscriber が購読する際の Published Language として機能
- ADR-010 §10-4 に従い、本ファイルが本 BC の対外契約となる

# DomainEvent 一覧

| Event | 発生条件 | 主な引数 | 購読側 |
|---|---|---|---|
| TemplateCreated | Create コマンド成功時 (NoTemplate → Draft、新規作成) | identifier / owner (CallerIdentifier) / name (TemplateName) / channel / initial body / initial variables / occurredAt | audit-log-record-subscriber |
| TemplateVariableAdded | AddVariable コマンド成功時 (Draft 内で variable 追加) | identifier / variable (TemplateVariable: name / variableType / required) / occurredAt | audit-log-record-subscriber |
| TemplateVariableRemoved | RemoveVariable コマンド成功時 (Draft 内で variable 削除) | identifier / variableName (文字列) / occurredAt | audit-log-record-subscriber |
| TemplateVariableUpdated | UpdateVariable コマンド成功時 (Draft 内で variable 更新) | identifier / variableName (文字列) / before (TemplateVariable spec) / after (TemplateVariable spec) / occurredAt | audit-log-record-subscriber |
| TemplateActivated | Activate コマンド成功時 (Draft → Active) | identifier / activatedAt / occurredAt | audit-log-record-subscriber |
| TemplateArchived | Archive コマンド成功時 (Active → Archived) | identifier / archivedAt / occurredAt | audit-log-record-subscriber |
| TemplateRevertedToDraft | RevertToDraft コマンド成功時 (Active → Draft) | identifier / revertedAt / occurredAt | audit-log-record-subscriber |

論理モデル (`../../domains/events.md` §テンプレートイベント) と一致 (ADR-011 §11-5 で `TemplateInitialized` → `TemplateCreated` rename、および TemplateVariable 系 3 variant の Published Language 化を確定)。

# 共通エンベロープ

すべての DomainEvent は以下の共通フィールドを持つ envelope に包んで発行する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | 重複排除キー |
| aggregateIdentifier | 集約識別子 | TemplateIdentifier | 1 | |
| aggregateType | 集約種別 | 文字列 | 1 | 固定値 `Template` |
| sequenceNumber | 集約内連番 | 整数 | 1 | 1 起点、楽観的並行制御に使用 |
| eventType | イベント種別 | 文字列 | 1 | 例: `TemplateCreated` / `TemplateVariableAdded` / `TemplateVariableRemoved` / `TemplateVariableUpdated` / `TemplateActivated` / `TemplateArchived` / `TemplateRevertedToDraft` |
| occurredAt | 発生時刻 | Instant | 1 | UTC |
| payload | ペイロード | (各 Event 固有の引数) | 1 | 上記 Event 一覧の引数 |

# 互換性方針

- 必須フィールドの削除・rename は破壊的変更とみなし ADR を必須とする。
- optional フィールドの追加は非破壊。
- enum variant の追加は非破壊 (購読側は未知 variant を `Unknown` として扱える設計を要求)。
- payload 構造の意味変更 (例: 同名フィールドの単位変更) は破壊的変更。

詳細な互換性管理 (envelope バージョニング、JSON Schema での明示) は別 ADR で確定する (ADR-010 §後続項目)。

# 内部 ACL からの参照

本 BC events を購読する他 BC の ACL 翻訳ルールは、購読側 BC の `acl.md` を参照する。本 BC の events 自体には他 BC への参照は含めない。

現状、Template events を他 BC が購読する経路はない (audit のみ)。Dispatch BC の `dispatch-validation-expansion-service` は Template の状態を ReadRepository 経由で同期取得するため events 購読は行わない。Dispatch BC の `template-snapshot.md` (snapshot ReadModel) は本 BC の events を購読対象とする可能性があるが、その射影規則は Dispatch BC 側 ACL の責務となる。

# 関連

- ADR-009 §9-7: `audit-log-record-subscriber` (購読側)
- ADR-010 §10-4: Published Language + 受信 BC ACL
- 論理モデル: `../../domains/events.md`
