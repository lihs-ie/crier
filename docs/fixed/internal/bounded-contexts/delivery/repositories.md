# Repositories (Port)

# コンテキスト

- Delivery BC が依存する永続化ポートの仕様
- 実装 (Firestore EventStore / ReadRepository) は本 BC の `infra` パッケージで提供
- 物理永続化仕様は `../../infrastructure/message.md` を参照
- ADR-001: Pure Event Sourcing + Firestore EventStore + Read Model 共用

# Port 一覧

## MessageEventStore (Write 側)

Message 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: MessageIdentifier, event: MessageEvent, expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は ConcurrencyConflict 種別の AppendError を返す |
| appends | identifier: MessageIdentifier, events: MessageEvent (1..N), expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記 |
| load | identifier: MessageIdentifier | MessageEvent (0..N) | クエリ | - | - | events を時系列順に読み込み。集約未存在時は空のリストを返す |

論理モデル: `../../domains/repositories.md` §メッセージイベントストア。

### AppendError (失敗時の戻り値)

論理モデル `../../domains/repositories.md` §追加エラー で定義される値オブジェクト。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| ConcurrencyConflict | expected: 整数, actual: 整数 | `expectedVersion` と現在保存件数の不一致 |
| StoreUnavailable | message: 文字列 | バックエンド I/O 失敗 (一過性) |
| EventValidationFailed | errors: ValidationError (1..N) | event ペイロードがスキーマ違反 |

## MessageReadRepository (Read 側)

Subscriber が構築した projection (Read Model) を照会する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: MessageIdentifier | Message (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| search | criteria: Criteria | Message (0..N) | クエリ | - | - | 検索条件で複数件取得。Criteria 定義は `message.md` §検索条件 (論理モデル `../../domains/message.md`) を参照 |

論理モデル: `../../domains/repositories.md` §メッセージ照会リポジトリ。

### Criteria (検索条件)

`MessageReadRepository.search` の引数。論理モデル (`../../domains/message.md` §検索条件) に従う。本 BC では追加フィールドを持たない。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 0..1 | この Caller に紐づく Dispatch から派生した Message を絞る |
| dispatch | 送信指示 | MessageDispatchIdentifier | 0..1 | 特定 Dispatch 配下の Message に絞る |
| phase | 状態フェーズ | DeliveryStatus | 0..N | 指定状態のいずれかに該当する Message を絞る |
| channel | チャネル | Channel | 0..N | 指定チャネルのいずれかに該当する Message を絞る |
| occurredFrom | 開始時刻 | Instant | 0..1 | `timeline.createdAt` がこの時刻以降 |
| occurredUntil | 終了時刻 | Instant | 0..1 | `timeline.createdAt` がこの時刻以前 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

# Identifier の扱い

- MessageEventStore は `MessageIdentifier` を主キーとし、Firestore コレクションパス `/aggregates/Message/{messageIdentifier}/events/{seq}` に対応 (物理仕様は `../../infrastructure/message.md`)
- MessageReadRepository は ReadModel コレクション `/messages/{messageIdentifier}` を参照し、`search` 用に `(caller, phase, channel, occurredAt)` の composite index を必要とする (詳細は infrastructure 設計書)

# 利用 UC・Subscriber

| UC / Subscriber | 利用するメソッド |
|---|---|
| send-message (チャネル別 dispatcher) | `MessageEventStore.load` → `appends` (StartDispatching / RecordAttempt) |
| enqueue-message (message-enqueue-subscriber) | `MessageEventStore.load` → `appends` (Suppress / OptOut / Schedule / Enqueue) |
| retry-message phase 1 (message-retry-schedule-subscriber) | `MessageEventStore.load` → `appends` (Retry) |
| retry-message phase 2 (message-enqueue-subscriber) | `MessageEventStore.load` → `appends` (Enqueue) |
| handle-provider-webhook (email/sms-webhook-handler-subscriber) | `MessageEventStore.load` → `appends` (MarkAsDelivered / MarkAsBounced / MarkAsRead / MarkAsClicked) |
| message-cascade-cancel | `MessageReadRepository.search` (非終端 Message 列挙) → `MessageEventStore.load` → `appends` (Cancel) |
| get-message | `MessageReadRepository.find` |
| search-message | `MessageReadRepository.search` |

# 楽観的並行制御

`MessageEventStore.appends` の `expectedVersion` 引数は楽観的並行制御に用いる。`load` で取得した events 件数と一致しない場合、`ConcurrencyConflict` 種別の `AppendError` が返る。各 Subscriber / Dispatcher は失敗時に nack して再 load し、最新 state を再評価する (詳細は各 Subscriber / UC 設計書を参照)。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier 引数 | `Identifier` (MessageIdentifier の基底、`../_shared-kernel/identifier.md`) |
| Criteria の occurredFrom / occurredUntil | `Instant` (`../_shared-kernel/instant-and-timeline.md`) |
| Criteria の channel / 各 event payload の channel | `Channel` (`../_shared-kernel/channel.md`) |
| AppendError.EventValidationFailed の errors | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 範囲外 (本ファイルでは触れない)

- バックエンド永続化実装 (Firestore コレクション設計、index 設計): `../../infrastructure/message.md` で扱う
- Read Model projection の構築タイミング (Subscriber 駆動 / 定期 rebuild): infrastructure 設計書の責務
- Snapshot 戦略 (パフォーマンス最適化として後付け)
- EventBus port: 横断インフラ層の責務であり、本 BC 個別の port は持たない (`../../domains/repositories.md` §イベントバス を参照)

# 関連

- 論理モデル: `../../domains/repositories.md` `../../domains/message.md`
- 物理仕様: `../../infrastructure/message.md`
- ADR-001 §5: Firestore EventStore + Read Model 共用
- ADR-010 §10-5: BC 内 `crier-delivery-infra` パッケージで実装
- 本 BC の集約定義: `message.md`
- 本 BC の Published Language: `events.md`
