# コンテキスト

- メッセージ送信

# 集約

## メッセージ送信 (MessageDispatch)

呼び出し元アプリから受領した通知送信指示を表す集約。
1 つの送信指示は 1 件以上の個別メッセージ (Message) に展開される。
単発送信・一括送信の双方を統一的に表現し、API 受領時の冪等性・全体キャンセル・配信集計の単位として機能する。

集約の状態は `MessageDispatchState` という値オブジェクトで、ライフサイクル各段階を variant として表現する。各 variant が固有のフィールド組を保持することで「`Cancelled` 状態なのに cancellation が空」「`Completed` 状態なのに inFlight が残っている」のような illegal state を構造的に排除する。

### 受領時フィールド (ReceivedFields)

集約の起点である `Received` 以降の variant が共通で保持するフィールド。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | MessageDispatchIdentifier | 1 | |
| requestIdentity | 依頼識別 | RequestIdentity | 1 | 呼び出し元と冪等性キーの組 |
| priority | 優先度 | DispatchPriority | 1 | Caller が送信依頼時に明示指定する優先度 |
| payload | 配信ペイロード | DispatchPayload | 1 | 直接コンテンツ指定 / テンプレート束縛のいずれか |
| intendedAddresses | 宛先 | Address | 1..N | 展開対象となる宛先のリスト |
| schedule | スケジュール | Schedule | 0..1 | 予約配信時のスケジュール情報 |
| timeline | タイムライン | Timeline | 1 | |

### 展開後フィールド (ExpandedFields)

`Expanded` 以降の variant が保持するフィールド。`ExpandedCounters` を持つことで「`total = succeeded + failed + filtered + inFlight`」が常に成立する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| received | 受領時フィールド | ReceivedFields | 1 | |
| counters | 配信集計 | ExpandedCounters | 1 | 展開後の集計値。inFlight を含む |

### 完了時フィールド (CompletedFields)

`Completed` variant が保持するフィールド。`CompletedCounters` には `inFlight` が存在せず、すべての Message が終端到達したことを型として保証する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| received | 受領時フィールド | ReceivedFields | 1 | |
| counters | 配信集計 | CompletedCounters | 1 | inFlight = 0 を型として保証 |

### 状態 (MessageDispatchState)

MessageDispatchState はライフサイクル各段階を表す。以下のいずれかを取る:

| variant | 保持フィールド | 終端 | 備考 |
| - | - | - | - |
| NoDispatch | - | | 集約イベント未発生 (`initialState`) |
| Received | received: ReceivedFields | | API で受領、検証待ち |
| Validating | received: ReceivedFields | | リクエスト全体の検証中 |
| Rejected | received: ReceivedFields, reason: RejectionReason | ✓ | 検証失敗。Message は展開されない |
| Expanding | received: ReceivedFields | | 個別 Message を生成中 |
| Expanded | expanded: ExpandedFields | | 全 Message の生成が完了 (intendedCount に一致) |
| Cancelled | expanded: ExpandedFields, cancellation: Cancellation | ✓ | 全体キャンセル。展開済み Message は連動して `Cancelled` に遷移する |
| Completed | completed: CompletedFields | ✓ | 全 Message が終端状態に到達 (inFlight = 0) |

### 不変条件

- `requestIdentity` は全 MessageDispatch にわたって一意 (同一の caller・冪等性キーによる重複送信を排除)
- `payload` が `TemplateBound` のとき、`intendedAddresses` のチャネル種別は 1 種類に統一されている (Template の `content` チャネルと一致)

### Decider

MessageDispatch 集約は **Decider パターン** で表現される。`decide` (コマンドからイベントを決定) と `evolve` (イベントで状態を更新) の 2 つの純粋関数で構成され、**Pure Event Sourcing** で永続化される。

#### コマンド (MessageDispatchCommand)

| variant | 引数 | 意味 |
| - | - | - |
| Receive | requestIdentity: RequestIdentity, priority: DispatchPriority, payload: DispatchPayload, intendedAddresses: Address (1..N), schedule: Schedule (0..1) | API で送信指示を受領 |
| StartValidating | - | リクエスト検証を開始 |
| Reject | reason: RejectionReason | 検証失敗 |
| StartExpansion | - | Message 展開を開始 |
| CompleteExpansion | - | 展開完了。展開件数は `intendedAddresses` の件数に等しい前提 |
| RecordMessageOutcome | newStatus: DeliveryStatus | 個別 Message の状態変化を counters に反映 |
| Cancel | reason: CancellationReason | 全体キャンセル |
| Complete | - | 全 Message が終端到達したことを記録 |

#### イベント (MessageDispatchEvent)

`events.md` の `MessageDispatchEvent` を参照。

#### decide

`decide` は受け取った MessageDispatchCommand と現在の MessageDispatchState から発生すべき MessageDispatchEvent のリストを決定する純粋関数。事前条件を満たさないコマンドが渡された場合は `MessageDispatchDecideError` を返す。

| コマンド | 事前条件 (state) | 成功時イベント | 事前条件違反時 |
| - | - | - | - |
| Receive(...) | NoDispatch | MessageDispatchReceived(...) | AlreadyReceived |
| StartValidating | Received | MessageDispatchValidationStarted | InvalidStateForCommand |
| Reject(reason) | Validating | MessageDispatchRejected(reason) | InvalidStateForCommand |
| StartExpansion | Validating | MessageDispatchExpansionStarted | InvalidStateForCommand |
| CompleteExpansion | Expanding | MessageDispatchExpanded(intendedCount) | InvalidStateForCommand |
| RecordMessageOutcome(newStatus) | Expanded / Cancelled (非終端 Message が残っている場合) | MessageDispatchCounterUpdated(newCounters) と (counters.isComplete() なら) MessageDispatchCompleted を追加発行 | InvalidStateForCommand |
| Cancel(reason) | 終端でない state (Received / Validating / Expanding / Expanded) | MessageDispatchCancelled(reason) | InvalidStateForCommand |
| Complete | Expanded かつ counters.isComplete() = true | MessageDispatchCompleted | InvalidStateForCommand。RecordMessageOutcome 経由で間接発行されるため明示呼び出しは少ない |

#### evolve

`evolve` は MessageDispatchState とイベントから次の MessageDispatchState を決定する純粋関数。失敗ケースは持たない。

| イベント | state 遷移 |
| - | - |
| MessageDispatchReceived(...) | NoDispatch → Received(received = ReceivedFields { ... }) |
| MessageDispatchValidationStarted | Received(r) → Validating(r) |
| MessageDispatchRejected(reason) | Validating(r) → Rejected(r, reason) |
| MessageDispatchExpansionStarted | Validating(r) → Expanding(r) |
| MessageDispatchExpanded(intendedCount) | Expanding(r) → Expanded(ExpandedFields { received = r, counters = ExpandedCounters の初期値 (total = intendedCount, inFlight = total) }) |
| MessageDispatchCancelled(reason) | (非終端 variant) → Cancelled(展開後フィールドへ昇格、cancellation = Cancellation { cancelledAt, reason })。Expanded 未到達なら counters は intendedCount を total として初期化 |
| MessageDispatchCounterUpdated(newCounters) | Expanded(e) → Expanded(e に counters = newCounters)、Cancelled(e, c) → Cancelled(e に counters = newCounters, c) |
| MessageDispatchCompleted | Expanded(e) → Completed(CompletedFields { received = e.received, counters = e.counters の inFlight 除外版 }) |

すべての evolve は対象 variant の `timeline` を `withUpdated(event.occurredAt)` する。

#### initialState

`NoDispatch`。`MessageDispatchReceived` イベントが evolve されるまでこの値。

#### isTerminal

`Rejected` / `Cancelled` / `Completed` のいずれかの variant のとき true。

### 補足: audienceSelector (将来拡張)

セグメント条件などから動的に宛先を解決する `audienceSelector` 方式は MVP では非対応。
受信者管理機能 (Subscriber / Audience の集約) が導入された段階で `intendedAddresses` の代替手段として追加する。

# 値オブジェクト

## メッセージ送信識別子 (MessageDispatchIdentifier)

メッセージ送信を一意に識別する値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | ULID | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | MessageDispatchIdentifier | ファクトリ | - | - | 新規 ULID で生成 (失敗しない) |
| from | value: 文字列 | MessageDispatchIdentifier | ファクトリ | - | - | ULID 形式検証付き。違反時は ValidationError を返す |
| equals | other: MessageDispatchIdentifier | 真偽値 | クエリ | - | - | 値の同一性 |

## メッセージ送信状態フェーズ (DispatchStatusPhase)

`MessageDispatchState` の variant 名を識別する軽量 enum。検索条件・ログ・状態の文字列化など、フィールドを伴わない参照に用いる。個別 Message の `DeliveryStatus` とは別軸で、依頼単位の進捗を表現する。

以下のいずれかを取る:

| 物理名 | 論理名 | 区分 | 終端 | 備考 |
| - | - | - | - | - |
| Received | 受領 | 受付 | | API で受領、検証待ち |
| Validating | 検証中 | 受付 | | リクエスト全体の検証中 |
| Rejected | 受領拒否 | 受付 | ✓ | 検証失敗。Message は展開されない |
| Expanding | 展開中 | 展開 | | 個別 Message を生成中 |
| Expanded | 展開済み | 展開 | | 全 Message の生成が完了 |
| Cancelled | キャンセル | 制御 | ✓ | 全体キャンセル |
| Completed | 完了 | 制御 | ✓ | 全 Message が終端状態に到達 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| isTerminal | - | 真偽値 | クエリ | 終端状態 (Rejected / Cancelled / Completed) か |
| canTransitionTo | other: DispatchStatusPhase | 真偽値 | クエリ | 状態機械の遷移許容判定 |

## 配信ペイロード (DispatchPayload)

送信指示が直接コンテンツを指定するか、テンプレート束縛で表現するかを variant で表現する値。「template 指定なのに variableValues が空」「template 未指定なのに variableValues がある」のような illegal state を排除する。

以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| DirectContent | content: Content | レンダリング不要のコンテンツを直接指定 |
| TemplateBound | template: TemplateIdentifier, values: TemplateVariableValue (0..N) | テンプレートと変数束縛を指定。`Template.validateBindings` で検証されてから集約に格納される |

### 不変条件

- `TemplateBound.values` 内に同一の `name` が 2 つ以上存在しない
- `TemplateBound.values` の各 `name` は参照先テンプレートが宣言する `TemplateVariable.name` のいずれかと一致
- 参照先テンプレートに宣言された必須変数 (`TemplateVariable.Required`) すべてに対応する `values` が存在する

> 注: 上記不変条件はテンプレートを参照しないと検証できないため、Application Service が `Template.validateBindings` を呼び `TemplateBindings` を構築した上で `TemplateBound` を組み立てる責務を持つ。

## 依頼識別 (RequestIdentity)

呼び出し元と冪等性キーの組によって 1 件の送信依頼を一意に識別する値。
冪等性キーは呼び出し元 (Caller) のスコープ内で意味を持つため、両者は単独では識別子として成立せず、必ず組として扱う。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 1 | |
| idempotencyKey | 冪等性キー | IdempotencyKey | 1 | |

### 不変条件

- 全 MessageDispatch にわたって RequestIdentity の値は一意 (同一値で複数回受領した場合、最初の受領のみ MessageDispatch を生成し、以降は同一の MessageDispatch を返す)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: RequestIdentity | 真偽値 | クエリ | - | - | caller と idempotencyKey の組としての同一性 |

## 冪等性キー (IdempotencyKey)

呼び出し元が送信依頼の重複受領を防ぐために指定するキー。
単独では意味を持たず、必ず Caller との組 (RequestIdentity) として扱われる。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | |

### 不変条件

- 値は 1 文字以上 255 文字以下
- 値に含められる文字は ASCII 印字可能文字 (`U+0021`〜`U+007E`) のみ (制御文字・空白不可)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | value: 文字列 | IdempotencyKey | ファクトリ | - | - | 形式検証付きで生成。違反時は ValidationError を返す |
| equals | other: IdempotencyKey | 真偽値 | クエリ | - | - | 値の同一性 |

## 呼び出し元識別子 (CallerIdentifier)

> `CallerIdentifier` の構造定義および Caller 集約の詳細は `caller.md` を参照。本ドキュメントでは型としてのみ参照する。

## 優先度 (DispatchPriority)

送信依頼の優先度を表す値。Caller が送信依頼時に明示指定し、Outbox publisher が priority 別の Pub/Sub topic ルーティングに用いる (ADR-001 参照)。

以下のいずれかを取る:

| 物理名 | 論理名 | 備考 |
| - | - | - |
| High | 高 | `dispatch.high` トピックへ publish |
| Normal | 通常 | `dispatch.normal` トピックへ publish (省略時のデフォルト) |
| Low | 低 | `dispatch.low` トピックへ publish |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| default | - | DispatchPriority | ファクトリ | - | - | `Normal` を返す (省略時のデフォルト) |
| topicSuffix | - | 文字列 | クエリ | - | - | Pub/Sub topic ルーティング用の suffix を返す (`high` / `normal` / `low`) |
| equals | other: DispatchPriority | 真偽値 | クエリ | - | - | 値の同一性 |

## キャンセル (Cancellation)

メッセージ送信のキャンセルを表す値。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| cancelledAt | キャンセル時刻 | Instant | 1 | |
| reason | キャンセル理由 | CancellationReason | 1 | |

### 不変条件

- `cancelledAt` は所属する `MessageDispatch.received.timeline.createdAt` 以降の時刻

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: Cancellation | 真偽値 | クエリ | - | - | 値の同一性 |

## 展開後配信集計 (ExpandedCounters)

`Expanded` / `Cancelled` variant が保持する配信集計値。`total = succeeded + failed + filtered + inFlight` が型として保証される。
集計は個別 Message の状態遷移をトリガーとした eventual consistency により更新される。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| total | 総数 | 整数 | 1 | 0 以上。展開対象の Message 数 |
| succeeded | 成功 | 整数 | 1 | 0 以上。`DeliveryStatus` が `Sent` / `Delivered` / `Read` / `Clicked` のいずれか |
| failed | 失敗 | 整数 | 1 | 0 以上。`DeliveryStatus` が `Bounced` / `Failed` / `Exhausted` のいずれか |
| filtered | 抑止 | 整数 | 1 | 0 以上。`DeliveryStatus` が `Rejected` / `Suppressed` / `OptedOut` / `Cancelled` のいずれか |
| inFlight | 配送中 | 整数 | 1 | 0 以上。終端状態に未到達の Message 数 |
| lastAggregatedAt | 最終集計時刻 | Instant | 1 | 集計値の最終更新時刻 |

### 不変条件

- 各カウンターは 0 以上
- `total = succeeded + failed + filtered + inFlight` (構築時にファクトリが保証)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| from | total: 整数, succeeded: 整数, failed: 整数, filtered: 整数, inFlight: 整数, lastAggregatedAt: Instant | ExpandedCounters | ファクトリ | - | - | 各値が 0 以上で total = 合計を満たすことを検証。違反時は ValidationError を返す |
| initial | total: 整数, at: Instant | ExpandedCounters | ファクトリ | total >= 0 | succeeded = failed = filtered = 0、inFlight = total | 展開直後の初期値 |
| recordTransitionTo | newStatus: DeliveryStatus | ExpandedCounters | クエリ (SEF) | - | newStatus に対応するカウンターが増加、inFlight 連動更新、lastAggregatedAt 更新 | 個別 Message の状態変化を反映した新 Counters を返す (Closure of Operations) |
| isComplete | - | 真偽値 | クエリ | - | - | inFlight = 0 |
| toCompleted | - | CompletedCounters | クエリ (SEF) | inFlight = 0 | - | inFlight を含まない CompletedCounters に変換。inFlight > 0 のときは事前条件違反 |
| successRate | - | 浮動小数点 | クエリ | - | - | `succeeded / total`。total = 0 のとき 0 を返す |
| totalProcessed | - | 整数 | クエリ | - | - | `succeeded + failed + filtered`。0 以上 |

## 完了時配信集計 (CompletedCounters)

`Completed` variant が保持する配信集計値。`inFlight` フィールドを持たないことで「`Completed` 状態なのに inFlight > 0」が表現不能になる。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| total | 総数 | 整数 | 1 | 0 以上 |
| succeeded | 成功 | 整数 | 1 | 0 以上 |
| failed | 失敗 | 整数 | 1 | 0 以上 |
| filtered | 抑止 | 整数 | 1 | 0 以上 |
| lastAggregatedAt | 最終集計時刻 | Instant | 1 | |

### 不変条件

- 各カウンターは 0 以上
- `total = succeeded + failed + filtered` (構築時にファクトリが保証)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| successRate | - | 浮動小数点 | クエリ | - | - | `succeeded / total`。total = 0 のとき 0 を返す |
| totalProcessed | - | 整数 | クエリ | - | - | `succeeded + failed + filtered` |

## 検索条件 (Criteria)

`MessageDispatchReadRepository.search` の引数として用いる検索条件を表す値オブジェクト。
指定されないフィールドはフィルタなし扱い。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| caller | 呼び出し元 | CallerIdentifier | 0..1 | Caller で絞る |
| phase | 状態フェーズ | DispatchStatusPhase | 0..N | 指定状態のいずれかに該当する Dispatch を絞る |
| receivedFrom | 受領開始時刻 | Instant | 0..1 | `received.timeline.createdAt` がこの時刻以降 |
| receivedUntil | 受領終了時刻 | Instant | 0..1 | `received.timeline.createdAt` がこの時刻以前 |
| limit | 取得上限 | 整数 | 0..1 | 結果件数の上限 |
| offset | 取得開始位置 | 整数 | 0..1 | ページング用 |

### 不変条件

- `limit` が指定される場合、1 以上
- `offset` が指定される場合、0 以上
- `receivedFrom` と `receivedUntil` の両方が指定される場合、`receivedFrom <= receivedUntil`
- `phase` のリストは空でない (指定する場合、最低 1 件)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| empty | - | Criteria | ファクトリ | - | - | 全フィールドが未指定の Criteria |
| isEmpty | - | 真偽値 | クエリ | - | - | 全フィールドが未指定か |

## decide エラー (MessageDispatchDecideError)

`MessageDispatch.decide` が事前条件違反で失敗した際に返すエラー。以下のいずれかを取る:

| variant | 引数 | 意味 |
| - | - | - |
| InvalidStateForCommand | currentPhase: DispatchStatusPhase, command: MessageDispatchCommand | 現状態でこのコマンドは適用不能 |
| AlreadyReceived | - | NoDispatch 以外で Receive を要求 |

# 仕様 (Specification)

## 配信開始可能仕様 (DispatchReadyToExpandSpec)

MessageDispatch が展開フェーズに進める状態かを判定する述語型 VO。
複数の条件 (state の variant、schedule の到達判定) が組み合わさるため、Specification として独立させる。

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isSatisfiedBy | dispatch: MessageDispatchState, now: Instant | 真偽値 | クエリ | - | - | dispatch が `Validating` variant かつ schedule 未指定または `schedule.isReadyAt(now)` |
