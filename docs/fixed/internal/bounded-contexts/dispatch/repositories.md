# Repositories (Port)

# コンテキスト

- Dispatch BC が依存する永続化ポートの仕様
- Pure Event Sourcing + CQRS により、Write 側 (`MessageDispatchEventStore`) と Read 側 (`MessageDispatchReadRepository`) を分離
- 実装 (Firestore EventStore / ReadRepository) は本 BC の `infra` パッケージ (`crier-dispatch-infra`) で提供
- 物理永続化仕様は `../../infrastructure/` 配下で別途定義

# Port 一覧

## MessageDispatchEventStore (Write 側)

MessageDispatch 集約のイベント列を append-only で永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: MessageDispatchIdentifier, event: MessageDispatchEvent, expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在保存件数と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は AppendError.ConcurrencyConflict |
| appends | identifier: MessageDispatchIdentifier, events: MessageDispatchEvent (1..N), expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在保存件数と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記 (展開フェーズで `MessageDispatchExpansionStarted` 〜 `MessageDispatchExpanded` をまとめて追記する用途を想定) |
| load | identifier: MessageDispatchIdentifier | MessageDispatchEvent (0..N) | クエリ | - | - | events を時系列順に読み込み。集約未存在時は空のリスト |

論理モデル: `../../domains/repositories.md` §メッセージ送信イベントストア

### 追加エラー (AppendError)

論理モデル `../../domains/repositories.md` §追加エラー で定義された AppendError を本 BC でも用いる。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| ConcurrencyConflict | expected: 整数, actual: 整数 | `expectedVersion` と現在保存件数の不一致 |
| StoreUnavailable | message: 文字列 | バックエンド I/O 失敗 (一過性) |
| EventValidationFailed | errors: ValidationError (1..N) | event ペイロードがスキーマ違反 |

## MessageDispatchReadRepository (Read 側)

MessageDispatch の Read Model を照会する port。Subscriber によって構築された projection を参照する。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: MessageDispatchIdentifier | MessageDispatch (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| findByRequestIdentity | requestIdentity: RequestIdentity | MessageDispatch (0..1) | クエリ | - | - | (caller, idempotencyKey) で単一取得。冪等性チェック用 |
| search | criteria: Criteria | MessageDispatch (0..N) | クエリ | - | - | 検索条件で複数件取得。ページング対応 (limit / offset)。totalCount / hasMore 算出のための集計 (count) も含む |
| findExpandedMessageSpec | messageDispatchIdentifier: MessageDispatchIdentifier, messageIdentifier: MessageIdentifier | ExpandedMessageSpec (0..1) | クエリ | - | - | 展開済み Message 1 件の仕様 (channel / sender / address / content / templateBinding / schedule) を取得。未存在時は 0..1 として未指定扱い (ADR-012 §12-1 で追加。Delivery BC の `message-enqueue-subscriber` が `MessageDispatchExpanded` 受信後に Cloud Run IAM 経由で呼び出す) |

論理モデル: `../../domains/repositories.md` §メッセージ送信照会リポジトリ

### Criteria 構造

`Criteria` の構造定義は `message-dispatch.md` の値オブジェクト一覧を参照。フィールド: caller (0..1) / phase (DispatchStatusPhase 0..N) / receivedFrom (0..1) / receivedUntil (0..1) / limit (0..1) / offset (0..1)。

### search の戻り値補足

`search` の戻り値は集約のリストに加え、`search-dispatches` UC の応答に必要な `totalCount` (criteria のフィルタ適用後の総件数) を含む形で実装する。具体的なシグネチャ (例: `(MessageDispatch (0..N), totalCount)` の組を返すか、Criteria が limit/offset を保持する形で 2 段階呼び出しするか) は `crier-dispatch-infra` の実装で確定する。

# Identifier の扱い

- `MessageDispatchEventStore` は `MessageDispatchIdentifier` を主キーとし、Firestore コレクションパス `/aggregates/MessageDispatch/{messageDispatchIdentifier}/events/{seq}` に対応 (物理仕様は `../../infrastructure/message-dispatch.md` を参照、執筆予定)
- `MessageDispatchReadRepository` は ReadModel コレクション `/dispatches/{messageDispatchIdentifier}` を参照する想定。`findByRequestIdentity` 用に `(caller, idempotencyKey)` の composite index を必要とする

# 利用 UC

| UC | 利用するメソッド | 用途 |
|---|---|---|
| message-dispatch | `MessageDispatchReadRepository.findByRequestIdentity` (冪等性チェック) → `MessageDispatchEventStore.appends(Receive)` | 新規受領 |
| validate-dispatch | `MessageDispatchEventStore.load` → `appends(StartValidating)` または `appends(StartValidating + Reject)` | 検証フェーズ |
| expand-dispatch | `MessageDispatchEventStore.load` → `appends(StartExpansion)` → `appends(CompleteExpansion)` | 展開フェーズ |
| cancel-dispatch | `MessageDispatchEventStore.load` → `appends(Cancel)` | 全体キャンセル |
| get-dispatch | `MessageDispatchReadRepository.find` | 状態照会 (read-only) |
| search-dispatches | `MessageDispatchReadRepository.search` | 検索 (read-only) |
| (Subscriber) dispatch-counter-update | `MessageDispatchEventStore.load` → `appends(MessageDispatchCounterUpdated [+ MessageDispatchCompleted])` | counters 更新 (Delivery BC events 翻訳の結果として) |

# 他 BC port への依存

本 BC の Application Service は以下の他 BC または横断 port に依存する。

| port | 提供元 | 用途 | 備考 |
|---|---|---|---|
| `EventBus` (`publish` / `publishes`) | 横断 (`crier-kernel` または横断インフラ層) | DomainEvent の発行 (Outbox 経由) | 論理モデル `../../domains/repositories.md` §イベントバス |
| `CallerSnapshotReadRepository` (本 BC 仮称) | 本 BC `crier-dispatch-infra` (CallerManagement BC events から構築) | `caller-snapshot.md` の Read Model 取得 | port の最終仕様は `caller-snapshot.md` §永続化 を参照。実装層で本 BC 独自 port を定義するか、CallerManagement BC の `CallerReadRepository.find` を Application Service 経由で呼ぶかは ADR-010 §10-5 の依存方向ルールを満たす範囲で実装層で決定 |
| `TemplateSnapshotReadRepository` (本 BC 仮称) | 本 BC `crier-dispatch-infra` (TemplateManagement BC events から構築) | `template-snapshot.md` の Read Model 取得 | 同上 |
| `MessageEventStore` (load のみ) | Delivery BC `crier-delivery-infra` | Message events から `dispatch` フィールド抽出 (`dispatch-counter-update-subscriber` のみ利用) | ADR-010 §10-5 の依存方向ルール上、本 BC が他 BC infra に直接依存することは禁止。本 port を本 BC ACL から呼ぶ場合は、Delivery BC が events スキーマと共に「load 用 port」を `crier-delivery-events` 側に切り出すか、Pub/Sub event payload に `dispatch` フィールドを含めるよう Delivery BC 側で events 仕様を調整する。最終形は Delivery BC events 仕様確定時に本ファイルを更新 |

> 注: 上記の他 BC port への依存は ADR-010 §10-5 の依存方向ルールに沿う形で慎重に整理する必要がある。`MessageEventStore` への依存は `dispatch-counter-update-subscriber` の現行設計 (`../../subscribers/dispatch-counter-update.md` シーケンス図参照) に基づくが、ADR-010 ルール厳守のためには Delivery BC events 自体に `dispatchIdentifier` を含める方が望ましい。`crier-delivery-events` の最終仕様で確定する。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier 引数 | `Identifier` (MessageDispatchIdentifier の基底) |
| event の `occurredAt` | `Instant` |
| AppendError.EventValidationFailed の errors | `ValidationError` |

# 関連

- 論理モデル: `../../domains/repositories.md` `../../domains/message-dispatch.md`
- 物理仕様: `../../infrastructure/` (執筆予定)
- ADR-001 §5: Firestore EventStore + Read Model 共用
- ADR-009 §9-7: 本 BC の各サービス (`caller-dispatch-api` / `dispatch-validation-expansion-service` / `dispatch-counter-update-subscriber`) が本 port を利用する
- ADR-010 §10-5: BC 内 `crier-dispatch-infra` パッケージで実装。依存方向ルール
- ADR-012 §12-1: `MessageDispatchReadRepository.findExpandedMessageSpec` の新規追加 (Delivery BC の `message-enqueue-subscriber` が Cloud Run IAM 経由で呼び出す Read 経路)
