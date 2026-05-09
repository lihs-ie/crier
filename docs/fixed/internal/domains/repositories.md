# コンテキスト

- 永続化 port (Repository)

本ドキュメントは crier の永続化境界を定義する。Pure Event Sourcing と CQRS を採用するため、Write 側 (events 保存) と Read 側 (read model 照会) を分離する。

## 命名規則

- **Write 側**: `XxxEventStore` (events を append-only で保存)
- **Read 側**: `XxxReadRepository` (projection された read model を照会)

# Write 側 (EventStore)

すべての EventStore は以下のメソッドを共有する。各メソッドは事前条件違反 (`expectedVersion` 不一致) や I/O エラー時に `AppendError` を返す。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | aggregateIdentifier, event, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 単一イベントを追加。`expectedVersion` が現在の保存件数と不一致なら `ConcurrencyConflict` を返す |
| appends | aggregateIdentifier, events: イベント (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 複数イベントを一括追加 (atomic)。同上の楽観的ロック検証 |
| load | aggregateIdentifier | イベント (0..N) | クエリ | 集約のイベント列を時系列順に読み込み。集約未存在時は空のリスト |

`expectedVersion` は楽観的並行制御に用いる。append 時に `loaded.length` と一致しない場合は `ConcurrencyConflict` 種別の `AppendError` が返る。
`load` は全イベントを返す (snapshot 採用時はパラメータ追加で部分読み込みに拡張可)。

## 追加エラー (AppendError)

EventStore の append / appends が失敗した際に返すエラー。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| ConcurrencyConflict | expected: 整数, actual: 整数 | `expectedVersion` と現在保存件数の不一致 |
| StoreUnavailable | message: 文字列 | バックエンド I/O 失敗 (一過性) |
| EventValidationFailed | errors: ValidationError (1..N) | event ペイロードがスキーマ違反 |

## メッセージイベントストア (MessageEventStore)

Message 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: MessageIdentifier, event: MessageEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: MessageIdentifier, events: MessageEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| load | identifier: MessageIdentifier | MessageEvent (0..N) | クエリ | 時系列順 |

## メッセージ送信イベントストア (MessageDispatchEventStore)

MessageDispatch 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: MessageDispatchIdentifier, event: MessageDispatchEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: MessageDispatchIdentifier, events: MessageDispatchEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| load | identifier: MessageDispatchIdentifier | MessageDispatchEvent (0..N) | クエリ | 時系列順 |

## 呼び出し元イベントストア (CallerEventStore)

Caller 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: CallerIdentifier, event: CallerEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: CallerIdentifier, events: CallerEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| load | identifier: CallerIdentifier | CallerEvent (0..N) | クエリ | 時系列順 |

## テンプレートイベントストア (TemplateEventStore)

Template 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: TemplateIdentifier, event: TemplateEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: TemplateIdentifier, events: TemplateEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| load | identifier: TemplateIdentifier | TemplateEvent (0..N) | クエリ | 時系列順 |

## サプレッションリストイベントストア (SuppressionListEventStore)

SuppressionList 集約のイベント列を永続化する port。集約識別子は `(caller, channel)` の複合鍵 (`SuppressionListIdentifier`、ADR-005 §2)。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: SuppressionListIdentifier, event: SuppressionListEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: SuppressionListIdentifier, events: SuppressionListEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す。初回 `AddSuppressionEntry` で `[SuppressionListInitialized, SuppressionEntryAdded]` を一括追記する用途を含む |
| load | identifier: SuppressionListIdentifier | SuppressionListEvent (0..N) | クエリ | 時系列順 |

## オプトアウトリストイベントストア (OptOutListEventStore)

OptOutList 集約のイベント列を永続化する port。集約識別子は `(caller, channel)` の複合鍵 (`OptOutListIdentifier`、ADR-005 §2)。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| append | identifier: OptOutListIdentifier, event: OptOutListEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す |
| appends | identifier: OptOutListIdentifier, events: OptOutListEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | 失敗時は AppendError を返す。初回 `AddOptOutEntry` で `[OptOutListInitialized, OptOutEntryAdded]` を一括追記する用途を含む |
| load | identifier: OptOutListIdentifier | OptOutListEvent (0..N) | クエリ | 時系列順 |

# Read 側 (ReadRepository)

ReadRepository は Subscriber によって構築された **projection (read model)** を照会する。
Write 側 (EventStore) とは別系統の永続化境界として扱う。

すべての ReadRepository は以下のメソッド命名規則を共有する:

| メソッド名 | 用途 |
| - | - |
| `find(identifier)` | 集約識別子による単一取得 |
| `findByXxx(...)` | 識別子以外のキーによる単一取得 |
| `search(criteria)` | 検索条件 (`Criteria` 値オブジェクト) による複数取得 |

`search` を持つ Repository には、対応する `Criteria` 値オブジェクトを必ず定義する。

> Criteria の命名: コンテキスト内の集約に対する検索条件のため接頭辞は付けず単に `Criteria` と命名する。各 Criteria の構造定義は対応するコンテキスト md (`message.md` / `message-dispatch.md` / `template.md` / `caller.md`) を参照。

`find` / `findByXxx` の戻り値は対象集約の値で、未存在時はカーディナリティ `0..1` の未指定を返す。

## メッセージ照会リポジトリ (MessageReadRepository)

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: MessageIdentifier | Message (0..1) | クエリ | 識別子で単一取得 |
| search | criteria: Criteria | Message (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `message.md` 参照 |

## メッセージ送信照会リポジトリ (MessageDispatchReadRepository)

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: MessageDispatchIdentifier | MessageDispatch (0..1) | クエリ | 識別子で単一取得 |
| findByRequestIdentity | requestIdentity: RequestIdentity | MessageDispatch (0..1) | クエリ | (caller, idempotencyKey) で単一取得。冪等性チェック用 |
| search | criteria: Criteria | MessageDispatch (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `message-dispatch.md` 参照 |

## 呼び出し元照会リポジトリ (CallerReadRepository)

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: CallerIdentifier | Caller (0..1) | クエリ | 識別子で単一取得 |
| findByServiceAccountEmail | serviceAccountEmail: ServiceAccountEmail | Caller (0..1) | クエリ | SA email で単一取得 (受付サービスの認証後の Caller 解決に用いる) |
| search | criteria: Criteria | Caller (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `caller.md` 参照 |

## テンプレート照会リポジトリ (TemplateReadRepository)

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: TemplateIdentifier | Template (0..1) | クエリ | 識別子で単一取得 |
| findByName | owner: CallerIdentifier, name: TemplateName | Template (0..1) | クエリ | (owner, name) の Caller スコープで単一取得 |
| search | criteria: Criteria | Template (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `template.md` 参照 |

## サプレッションリスト照会リポジトリ (SuppressionListReadRepository)

SuppressionList の Read Model を照会する port。集約識別子は `(caller, channel)` の複合鍵 (ADR-005 §2)。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: SuppressionListIdentifier | SuppressionList (0..1) | クエリ | 複合鍵 `(caller, channel)` で単一取得 |
| contains | caller: CallerIdentifier, channel: Channel, address: Address | 真偽値 | クエリ | 指定 address のエントリが存在するか (ADR-005 §7)。送信前のサプレッション判定で利用 |
| search | criteria: Criteria | SuppressionList (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `suppression-list.md` 参照 |

## オプトアウトリスト照会リポジトリ (OptOutListReadRepository)

OptOutList の Read Model を照会する port。集約識別子は `(caller, channel)` の複合鍵 (ADR-005 §2)。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| find | identifier: OptOutListIdentifier | OptOutList (0..1) | クエリ | 複合鍵 `(caller, channel)` で単一取得 |
| contains | caller: CallerIdentifier, channel: Channel, address: Address | 真偽値 | クエリ | 指定 address のエントリが存在するか (ADR-005 §7)。送信前のオプトアウト判定で利用 |
| search | criteria: Criteria | OptOutList (0..N) | クエリ | 検索条件で複数取得。Criteria 定義は `opt-out-list.md` 参照 |

# イベントバス (EventBus)

ドメインイベントを Subscriber に配信する port。
非同期配信を前提とする。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| publish | event: DomainEvent | (成功時は副作用のみ) | コマンド | 単一イベントを発行。失敗時は PublishError を返す |
| publishes | events: DomainEvent (1..N) | (成功時は副作用のみ) | コマンド | 複数イベントを一括発行 (atomic)。同上 |

EventStore に events を append したのち、同一トランザクション内で `EventBus.publishes` を呼ぶ (Transactional Outbox パターン)。Subscriber は `subscribers.md` 参照。

## 発行エラー (PublishError)

EventBus の publish / publishes が失敗した際に返すエラー。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| BusUnavailable | message: 文字列 | バックエンド I/O 失敗 |
| EventSerializationFailed | errors: ValidationError (1..N) | event ペイロードのシリアライズに失敗 |

# 設計原則

1. **Port (interface) はドメイン層に定義**: Repository / EventStore / EventBus はすべて port としてドメイン層に置く。実装層 (永続化詳細) はドメイン層から見えない
2. **Write と Read の分離**: 書き込みは EventStore のみ、読み取りは ReadRepository のみ。両者で同じデータ構造を共有しない (CQRS)
3. **集約境界と一致**: 各 EventStore / ReadRepository は 1 つの集約に対応 (1:1)
4. **Criteria は不変な値オブジェクト**: search の検索条件は値オブジェクトで表現し、未指定フィールドはフィルタなし扱い
5. **永続化詳細はドメイン外**: Event Store のバックエンド種別、ReadRepository のデータソースはドメイン層で意識しない

# 範囲外 (本ドキュメントでは触れない)

- 各 Repository / EventStore のバックエンド永続化実装
- Snapshot 戦略 (パフォーマンス最適化として後付け)
- 楽観的ロック競合時の具体的なリカバリ手順
- ReadModel projection の構築タイミング (Subscriber が逐次更新するか、定期 rebuild するか)
- 読み取り一貫性レベル (eventual / strong / read-your-writes 等の選択)
