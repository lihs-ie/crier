# Repositories (Port)

# コンテキスト

- SuppressionAndOptOut BC が依存する永続化ポートの仕様
- 本 BC は SuppressionList / OptOutList の 2 集約を持つため、Write 側 / Read 側それぞれ 2 系統の port を持つ (合計 4 port)
- 実装 (Firestore EventStore / ReadRepository) は本 BC の `infra` パッケージで提供
- 物理永続化仕様は `../../infrastructure/suppression-list.md` / `../../infrastructure/opt-out-list.md` を参照
- 命名規則は `docs/fixed/internal/domains/repositories.md` の「Write 側: `XxxEventStore` / Read 側: `XxxReadRepository`」に従う

# Port 一覧

## SuppressionListEventStore (Write 側)

SuppressionList 集約のイベント列を永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: SuppressionListIdentifier, event: SuppressionListEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | expectedVersion が現在 version と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は AppendError.ConcurrencyConflict |
| appends | identifier: SuppressionListIdentifier, events: SuppressionListEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | expectedVersion が現在 version と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記 (例: 初回 `AddSuppressionEntry` で `[SuppressionListInitialized, SuppressionEntryAdded]` を一括追記) |
| load | identifier: SuppressionListIdentifier | SuppressionListEvent (0..N) | クエリ | - | - | events を時系列順に読み込み。集約未存在時は空リスト |

### 追加エラー (AppendError)

すべての EventStore で共有 (論理モデル `../../domains/repositories.md` §追加エラー)。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| ConcurrencyConflict | expected: 整数, actual: 整数 | `expectedVersion` と現在保存件数の不一致 |
| StoreUnavailable | message: 文字列 | バックエンド I/O 失敗 (一過性) |
| EventValidationFailed | errors: ValidationError (1..N) | event ペイロードがスキーマ違反 |

## SuppressionListReadRepository (Read 側)

SuppressionList の Read Model を照会する port。Subscriber によって構築された projection を参照する (CQRS、論理モデル `../../domains/repositories.md` §Read 側)。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: SuppressionListIdentifier | SuppressionList (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| search | criteria: Criteria | SuppressionList (0..N) | クエリ | - | - | 検索条件で複数件取得。Criteria 定義は `suppression-list.md` 参照。Caller アーカイブ連鎖時の列挙に使用 |

### Criteria (再掲、論理モデル `../../domains/suppression-list.md` §検索条件)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | サプレッションリストは Caller スコープのため必須 |
| channel | チャネル | Channel | 1 | 集約識別子の構成要素のため必須 |
| address | 宛先 | Address | 0..1 | `contains` 判定用に指定 |
| phase | フェーズ | SuppressionListStatePhase | 0..1 | `Active` 集約のみに絞る等 |

#### 不変条件

- `address` を指定する場合、`address.channel` は `channel` と一致しなければならない

> 注: 論理モデル `../../domains/suppression-list.md` §検索条件では `caller` / `channel` を必須としているが、Caller アーカイブ連鎖 (`suppression-list-archive-subscriber`) では `caller` のみを指定し全 Channel に対する Active な SuppressionList を列挙する用途が存在する。この用途では Criteria の `channel` を必須とする論理モデルの定義に対する例外として、本 BC 実装では `channel` を 0..1 で扱うかすべての Channel 種類で逐次 search を実行するかを `infrastructure/suppression-list.md` で確定する。

## OptOutListEventStore (Write 側)

OptOutList 集約のイベント列を永続化する port。SuppressionListEventStore と対称的な構造を持つ。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: OptOutListIdentifier, event: OptOutListEvent, expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | expectedVersion が現在 version と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は AppendError.ConcurrencyConflict |
| appends | identifier: OptOutListIdentifier, events: OptOutListEvent (1..N), expectedVersion: 整数 | (成功時は副作用のみ) | コマンド | expectedVersion が現在 version と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記 (例: 初回 `AddOptOutEntry` で `[OptOutListInitialized, OptOutEntryAdded]` を一括追記) |
| load | identifier: OptOutListIdentifier | OptOutListEvent (0..N) | クエリ | - | - | events を時系列順に読み込み。集約未存在時は空リスト |

## OptOutListReadRepository (Read 側)

OptOutList の Read Model を照会する port。SuppressionListReadRepository と対称的な構造を持つ。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: OptOutListIdentifier | OptOutList (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| search | criteria: Criteria | OptOutList (0..N) | クエリ | - | - | 検索条件で複数件取得。Criteria 定義は `opt-out-list.md` 参照 |

### Criteria (再掲、論理モデル `../../domains/opt-out-list.md` §検索条件)

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | オプトアウトリストは Caller スコープのため必須 |
| channel | チャネル | Channel | 1 | 集約識別子の構成要素のため必須 |
| address | 宛先 | Address | 0..1 | `contains` 判定用に指定 |
| phase | フェーズ | OptOutListStatePhase | 0..1 | `Active` 集約のみに絞る等 |

#### 不変条件

- `address` を指定する場合、`address.channel` は `channel` と一致しなければならない

# 識別子の扱い (複合鍵)

本 BC の集約識別子は `(callerIdentifier, channel)` の複合鍵 (ADR-005 §2)。

| 集約 | EventStore の主キー | ReadModel コレクション (物理仕様は `infrastructure/` 参照) |
|---|---|---|
| SuppressionList | `SuppressionListIdentifier(caller, channel)` | `/suppressionLists/{caller}_{channel}` 等 |
| OptOutList | `OptOutListIdentifier(caller, channel)` | `/optOutLists/{caller}_{channel}` 等 |

複合鍵の物理表現 (連結区切り文字、Firestore コレクションパス) は本 port 仕様の対象外で、`infrastructure/suppression-list.md` / `infrastructure/opt-out-list.md` で確定する。

# 利用 UC / Subscriber

| UC / Subscriber | 利用するメソッド | 用途 |
|---|---|---|
| operator-purge-suppression-entries (UC) | SuppressionListEventStore.`load` / `appends` または OptOutListEventStore.`load` / `appends` | events 復元 + Tombstone Event 永続化 |
| suppression-list-auto-update-subscriber | SuppressionListEventStore.`load` / `appends` (および MessageEventStore / MessageDispatchEventStore) | HardBounce / SpamReport 検出時のエントリ追加 |
| suppression-list-archive-subscriber | SuppressionListReadRepository.`search` (Criteria.caller + phase=Active) → SuppressionListEventStore.`load` / `appends` | Caller アーカイブ連鎖の Active な SuppressionList 列挙 + ArchiveList |
| opt-out-list-archive-subscriber | OptOutListReadRepository.`search` (Criteria.caller + phase=Active) → OptOutListEventStore.`load` / `appends` | Caller アーカイブ連鎖の Active な OptOutList 列挙 + ArchiveList |
| Delivery BC `message-enqueue-subscriber` (送信前ガード) | SuppressionListReadRepository.`find` / OptOutListReadRepository.`find` | 送信前のサプレッション / オプトアウト判定 (本 BC の port を Delivery BC が直接利用する形で実装、ADR-009 §9-7) |

> 注: Delivery BC の `message-enqueue-subscriber` は本 BC の events を購読せず、`SuppressionListReadRepository.find((caller, channel))` および `OptOutListReadRepository.find((caller, channel))` を直接呼び出して `contains(address)` 判定を行う方式を採る。これは Dispatch BC の `dispatch-validation-expansion-service` が TemplateManagement BC の `TemplateReadRepository` を直接利用するパターン (template-management/README.md) と同形式である。

# EventBus

ドメインイベントを Subscriber に配信する port は本 BC では他 BC と共通の `EventBus` を利用する (論理モデル `../../domains/repositories.md` §イベントバス)。

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| publish | event: DomainEvent | (成功時は副作用のみ) | コマンド | 単一イベントを発行。失敗時は PublishError |
| publishes | events: DomainEvent (1..N) | (成功時は副作用のみ) | コマンド | 複数イベントを一括発行 (atomic)。同上 |

EventStore に events を append したのち、同一トランザクション内で `EventBus.publishes` を呼ぶ (Transactional Outbox パターン)。

## 発行エラー (PublishError)

| variant | 引数 | 意味 |
| - | - | - |
| BusUnavailable | message: 文字列 | バックエンド I/O 失敗 |
| EventSerializationFailed | errors: ValidationError (1..N) | event ペイロードのシリアライズに失敗 |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier 引数 | `Identifier` (SuppressionListIdentifier / OptOutListIdentifier の基底) |
| Criteria.channel | `Channel` |
| ValidationError | `ValidationError` (EventValidationFailed の引数) |

# 設計原則 (論理モデル `../../domains/repositories.md` §設計原則 を踏襲)

1. **Port (interface) はドメイン層に定義**: 本 BC の 4 port (SuppressionListEventStore / SuppressionListReadRepository / OptOutListEventStore / OptOutListReadRepository) はすべて `crier-suppression-and-opt-out-domain` パッケージに置く (実装パッケージ名は ADR-010 §10-2 / §10-5 で確定)。
2. **Write と Read の分離**: 書き込みは EventStore のみ、読み取りは ReadRepository のみ。両者で同じデータ構造を共有しない (CQRS)。
3. **集約境界と一致**: 各 EventStore / ReadRepository は 1 つの集約に対応 (1:1)。本 BC では集約 2 種に対し port 4 種。
4. **Criteria は不変な値オブジェクト**: search の検索条件は値オブジェクトで表現し、未指定フィールドはフィルタなし扱い。
5. **永続化詳細はドメイン外**: Event Store のバックエンド種別、ReadRepository のデータソースはドメイン層で意識しない。

# 範囲外 (本ファイルでは触れない)

- 各 Repository / EventStore の物理永続化仕様 (Firestore コレクションパス、複合鍵の連結区切り文字、ReadModel projection の構築タイミング) → `../../infrastructure/suppression-list.md` / `../../infrastructure/opt-out-list.md`
- Snapshot 戦略 (パフォーマンス最適化として後付け)
- 楽観的ロック競合時の具体的なリカバリ手順
- 読み取り一貫性レベル (eventual / strong / read-your-writes 等の選択)

# 関連

- 論理モデル: `../../domains/repositories.md` (Write 側 / Read 側の共通仕様) / `../../domains/suppression-list.md` / `../../domains/opt-out-list.md`
- 物理仕様: `../../infrastructure/suppression-list.md` / `../../infrastructure/opt-out-list.md`
- ADR-001 §5: Firestore EventStore + Read Model 共用
- ADR-005 §3 / §7: 永続化方式 / ReadRepository 仕様
- ADR-010 §10-5: BC 内 `crier-suppression-and-opt-out-infra` パッケージで実装
- 集約定義: `suppression-list.md` / `opt-out-list.md`
- 内部 ACL: `acl.md` (本 BC の Subscriber が他 BC events を購読する際の port 利用パターン)
