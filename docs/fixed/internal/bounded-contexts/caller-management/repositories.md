# Repositories (Port)

# コンテキスト

- CallerManagement BC が依存する永続化ポートの仕様
- 実装 (Firestore EventStore / ReadRepository) は本 BC の `infra` パッケージで提供
- Pure Event Sourcing + CQRS 原則に従い、Write 側 (`CallerEventStore`) と Read 側 (`CallerReadRepository`) を分離
- 本 BC は Caller の真のオーナーであり、他 BC の `caller-snapshot.md` projection は本 BC events から構築されるが、本 BC 自身は他 BC の snapshot を作る側ではない

# Port 一覧

## CallerEventStore (Write 側)

Caller 集約の events を append-only で永続化する port。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| append | identifier: CallerIdentifier, event: CallerEvent, expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | sequenceNumber が +1 された events サブコレクションに追加 | 単一 event の追記。version 不一致時は AppendError.ConcurrencyConflict を返す |
| appends | identifier: CallerIdentifier, events: CallerEvent (1..N), expectedVersion: 整数 | (なし) | コマンド | expectedVersion が現在 version と一致 | events 全件が同一トランザクションで追記、version は events 件数分加算 | 複数 event の atomic 追記。失敗時は AppendError を返す |
| load | identifier: CallerIdentifier | CallerEvent (0..N) | クエリ | - | - | 集約の events 列を時系列順に読み込み。集約未存在時は空のリスト |

論理モデル: `../../domains/repositories.md` § CallerEventStore と一致。

### AppendError

`append` / `appends` が失敗した際に返すエラー。Shared Kernel で共通定義される (`../../domains/repositories.md` § AppendError 参照、本 BC でも同一定義を利用)。

| variant | 引数 | 意味 |
| - | - | - |
| ConcurrencyConflict | expected: 整数, actual: 整数 | `expectedVersion` と現在保存件数の不一致 |
| StoreUnavailable | message: 文字列 | バックエンド I/O 失敗 (一過性) |
| EventValidationFailed | errors: ValidationError (1..N) | event ペイロードがスキーマ違反 |

## CallerReadRepository (Read 側)

Caller 集約の Read Model (projection) を照会する port。Read Model は本 BC の Subscriber が events から逐次構築する (詳細は infrastructure 設計書、本ファイルの範囲外)。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| find | identifier: CallerIdentifier | Caller (0..1) | クエリ | - | - | Read Model から識別子で取得。未存在時は 0..1 として未指定扱い |
| findByServiceAccountEmail | serviceAccountEmail: ServiceAccountEmail | Caller (0..1) | クエリ | - | - | SA email で単一取得 (受付サービスの認証後の Caller 解決に用いる)。Purged 済み (sentinel 値) で問い合わせた場合は常に未指定 |
| search | criteria: Criteria | (Caller (0..N), totalCount: 整数) | クエリ | - | - | 検索条件で複数件取得。`Criteria` 定義は `caller.md` 参照。totalCount は limit/offset 適用前のフィルタ後件数 |

論理モデル: `../../domains/repositories.md` § CallerReadRepository と一致。

### find / findByServiceAccountEmail の戻り値構造

戻り値の Caller は `caller.md` 集約の完全状態を表す。`webhook = Enabled(configuration)` の場合、`configuration.signingSecret` は **Read Model 上では masked 値 (`***`) で保持される** か、または ReadRepository が呼び出された UC のコンテキストに応じてアプリ層でマスキングされる。

| 状況 | signingSecret の表現 |
|---|---|
| `register-caller` / `edit-caller` のレスポンス生成時 | 平文 (生成直後の 1 回限り、UC 仕様参照) |
| `get-caller` / `search-caller` のレスポンス生成時 | masked (`***`) |
| `caller-webhook-notify-subscriber` の HTTP 送信時 | 平文 (HMAC 計算のため一時的に必要、constant-time 比較) |

Read Model の物理表現はマスキングまたは KMS 暗号化のいずれかで保護される (詳細は infrastructure 設計書)。

### search の Criteria

`caller.md` § 検索条件 (Criteria) を参照。

| フィールド名 | 論理名 | 型 | 保持数 |
|---|---|---|---|
| phase | 状態フェーズ | CallerStatePhase | 0..N |
| serviceAccountEmailDomain | SA email ドメイン | 文字列 | 0..1 |
| limit | 取得上限 | 整数 | 0..1 |
| offset | 取得開始位置 | 整数 | 0..1 |

### 補助 Index: ServiceAccountEmail 一意性保証

`ServiceAccountEmail` は全 Caller にわたって一意 (`caller.md` § 不変条件)。本 BC は Read Model 内に SA email → CallerIdentifier の補助 index を持つ。

| index 名 | キー | 値 | 用途 |
|---|---|---|---|
| ServiceAccountEmailIndex | normalizedServiceAccountEmail (文字列) | CallerIdentifier | `register-caller` UC の重複チェック / `archive-caller` UC の Caller 本人解決 / `findByServiceAccountEmail` の実装 |

`CallerPiiPurged` 適用時、本 index から該当 entry が完全削除される (ADR-008 §6)。これにより同一 SA email の再登録は不可となる (Purged Caller の identifier とは異なる新規 identifier を要求する形)。物理的な index 操作は `infra` 層の Subscriber が `CallerPiiPurged` を購読して反映する。

# Identifier の扱い

- `CallerEventStore` は `CallerIdentifier` を主キーとし、Firestore コレクションパス `/aggregates/Caller/{callerIdentifier}/events/{seq}` に対応 (物理仕様は `../../infrastructure/caller.md`、別途確定)
- `CallerReadRepository` は ReadModel コレクション `/callers/{callerIdentifier}` を参照し、`findByServiceAccountEmail` 用に `/callerServiceAccountIndex/{normalizedServiceAccountEmail}` の補助 index を必要とする
- `search` は `phase` / `serviceAccountEmailDomain` / `timeline.updatedAt` 等を含む composite index を必要とする (詳細は infrastructure 設計書)

# 利用 UC

| UC | 利用するメソッド |
|---|---|
| register-caller | `findByServiceAccountEmail` (重複検証) → `appends(CallerRegistered)` |
| edit-caller (Suspend / Resume / Revoke) | `load` → `appends(該当イベント)` |
| edit-caller (ConfigureWebhook / ClearWebhook / RotateWebhookSecret) | `load` → `appends(該当イベント)` |
| archive-caller (本人) | `findByServiceAccountEmail` (SA email から CallerIdentifier 解決) → `load` → `appends(CallerArchived(RequestedByCaller))` |
| operator-archive-caller | `load` → `appends(CallerArchived(OperatorOverride(note)))` |
| operator-purge-caller-pii | `load` → `appends(CallerPiiPurged(OperatorOverride(note)))` |
| get-caller | `find` |
| search-caller | `search` |

# 利用 Subscriber

| Subscriber | 利用するメソッド | 用途 |
|---|---|---|
| `caller-pii-retention-purge-subscriber` | `search(Criteria { phase: [Archived] })` / `load` / `appends(CallerPiiPurged(AutomaticByRetention(36)))` | Archived 状態 36 ヶ月超過の Caller を列挙 → PII Tombstone (ADR-008) |
| `caller-webhook-notify-subscriber` | `find` | 他 BC events を受信した際の Caller 解決 (Webhook 設定取得) |
| `system-automatic-archive-subscriber` (個別 trigger 起票時) | `load` / `appends(CallerArchived(SystemAutomatic(trigger)))` | 個別判定ロジック該当時の自動アーカイブ (ADR-007) |

# EventBus との関係

本 BC の Subscriber および UC は `CallerEventStore.appends` の後に `EventBus.publishes` を呼び、Pub/Sub 経由で events を配信する (Transactional Outbox パターン)。

`EventBus` は Shared Kernel として共通定義される (`../../domains/repositories.md` § EventBus 参照)。本 BC では追加の port 拡張は持たない。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier 引数 | `Identifier` (CallerIdentifier の基底) |
| occurredAt フィールド (events) | `Instant` |
| 入力検証 | `ValidationError` (`AppendError.EventValidationFailed` の引数) |

# 関連

- 論理モデル: `../../domains/repositories.md` / `../../domains/caller.md` / `../../domains/events.md`
- 物理仕様: `../../infrastructure/caller.md` (別途確定、本ファイルの範囲外)
- 本 BC 集約: `caller.md`
- 本 BC Published Language: `events.md`
- 本 BC ACL: `acl.md`
- ADR-001 §5: Firestore EventStore + Read Model 共用
- ADR-008 §6: ReadModel への CallerPiiPurged 反映 (補助 index 削除)
- ADR-009 §9-7: 本 BC の 5 サービス (利用側)
- ADR-010 §10-5: BC 内 `crier-caller-management-infra` パッケージで実装
