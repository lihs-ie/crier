# Repositories (Port)

# コンテキスト

- TemplateManagement BC が依存する永続化ポートの仕様
- 実装 (Firestore EventStore / ReadRepository) は本 BC の `infra` パッケージで提供
- 物理永続化仕様は `../../infrastructure/template.md` を参照

# Port 一覧

## TemplateEventStore (Write 側)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: TemplateIdentifier, event: TemplateEvent, expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は ConcurrencyConflict |
| appends | identifier: TemplateIdentifier, events: TemplateEvent (1..N), expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記 |
| load | identifier: TemplateIdentifier | (集約 state, 現在 version) | クエリ | - | - | events を再生して現在状態を構築。集約未存在時は (NoTemplate, 0) を返す |

論理モデル: `../../domains/repositories.md` の Write 系仕様

## TemplateReadRepository (Read 側)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: TemplateIdentifier | Template (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| findByName | owner: CallerIdentifier, name: TemplateName | Template (0..1) | クエリ | - | - | Caller 内一意 name で取得 |
| search | criteria: Criteria | Template (0..N) | クエリ | - | - | 検索条件で複数件取得。ページング対応 |

# Identifier の扱い

- TemplateEventStore は `TemplateIdentifier` を主キーとし、Firestore コレクションパス `/aggregates/Template/{templateIdentifier}/events/{seq}` に対応 (物理仕様は `../../infrastructure/template.md`)
- TemplateReadRepository は ReadModel コレクション `/templates/{templateIdentifier}` を参照し、`findByName` 用に `(owner, name)` の composite index を必要とする (詳細は infrastructure 設計書)

# 利用 UC

| UC | 利用するメソッド |
|---|---|
| create-template | `findByName` (重複検証) → `appends(Initialize)` |
| activate-template | `load` → `appends(Activate)` |
| get-template | `find` |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier 引数 | `Identifier` (TemplateIdentifier の基底) |

# 関連

- 論理モデル: `../../domains/repositories.md` `../../domains/template.md`
- 物理仕様: `../../infrastructure/template.md`
- ADR-001 §5: Firestore EventStore + Read Model 共用
- ADR-010 §10-5: BC 内 `crier-template-management-infra` パッケージで実装
