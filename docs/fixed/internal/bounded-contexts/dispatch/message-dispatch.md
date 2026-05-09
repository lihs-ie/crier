# メッセージ送信 (MessageDispatch)

# コンテキスト

- Dispatch BC が所有する集約
- 呼び出し元 (Caller) から受領した送信指示を表現
- 1 件の送信指示 = 1 件以上の Message に展開される単位
- Decider パターン (`decide` / `evolve`) で表現され、Pure Event Sourcing で永続化
- ライフサイクル: NoDispatch → Received → Validating → (Rejected ✓ | Expanding → Expanded → (Cancelled ✓ | Completed ✓))
- `requestIdentity` (caller × idempotencyKey) の一意性により API 受領時の冪等性を保証

# 集約

## MessageDispatch

論理モデル (`../../domains/message-dispatch.md` §メッセージ送信) と完全一致する。本 BC では論理モデルの仕様をそのまま実装する。

集約の状態は `MessageDispatchState` という値オブジェクトで、ライフサイクル各段階を variant として表現する。各 variant が固有のフィールド組を保持することで「`Cancelled` 状態なのに cancellation が空」「`Completed` 状態なのに inFlight が残っている」のような illegal state を構造的に排除する。

主要構成 (詳細は論理モデル参照):

- 受領時フィールド (ReceivedFields): `identifier` / `requestIdentity` / `priority` / `payload` / `intendedAddresses` / `schedule` / `timeline`
- 展開後フィールド (ExpandedFields): `received` + `counters: ExpandedCounters` (inFlight を含む)
- 完了時フィールド (CompletedFields): `received` + `counters: CompletedCounters` (inFlight 不在で型として終端を保証)
- 状態 (MessageDispatchState): NoDispatch / Received / Validating / Rejected / Expanding / Expanded / Cancelled / Completed の 8 variant
- Decider コマンド: Receive / StartValidating / Reject / StartExpansion / CompleteExpansion / RecordMessageOutcome / Cancel / Complete

# 値オブジェクト

論理モデル (`../../domains/message-dispatch.md` §値オブジェクト) で定義された以下を本 BC で使用する。

| 値オブジェクト | 役割 | 一次ソース |
|---|---|---|
| MessageDispatchIdentifier | MessageDispatch の識別子 (Shared Kernel の Identifier 基底に従う) | `../../domains/message-dispatch.md` §メッセージ送信識別子 |
| DispatchStatusPhase | MessageDispatchState の variant 名を識別する軽量 enum (検索条件・ログ用) | `../../domains/message-dispatch.md` §メッセージ送信状態フェーズ |
| RequestIdentity | (caller, idempotencyKey) の組による依頼一意識別 | `../../domains/message-dispatch.md` §依頼識別 |
| IdempotencyKey | 呼び出し元スコープの冪等性キー (1〜255 文字、ASCII 印字可能文字) | `../../domains/message-dispatch.md` §冪等性キー |
| DispatchPriority | High / Normal / Low の 3 variant。Outbox publisher の topic ルーティングに用いる | `../../domains/message-dispatch.md` §優先度 |
| DispatchPayload (DirectContent / TemplateBound) | 直接コンテンツ指定 / テンプレート束縛の variant | `../../domains/message-dispatch.md` §配信ペイロード |
| Cancellation | (cancelledAt, reason) の組 | `../../domains/message-dispatch.md` §キャンセル |
| ExpandedCounters | total / succeeded / failed / filtered / inFlight / lastAggregatedAt | `../../domains/message-dispatch.md` §展開後配信集計 |
| CompletedCounters | total / succeeded / failed / filtered / lastAggregatedAt (inFlight なし) | `../../domains/message-dispatch.md` §完了時配信集計 |
| Criteria | search の検索条件 (caller / phase / receivedFrom / receivedUntil / limit / offset) | `../../domains/message-dispatch.md` §検索条件 |
| MessageDispatchDecideError | Decider のエラー値 (BC ごと独自定義、Shared Kernel に含めない) | `../../domains/message-dispatch.md` §decide エラー |

# 仕様 (Specification)

| 仕様 | 役割 | 一次ソース |
|---|---|---|
| DispatchReadyToExpandSpec | MessageDispatch が展開フェーズに進める状態かを判定する述語型 VO | `../../domains/message-dispatch.md` §配信開始可能仕様 |

# Decider

論理モデル (`../../domains/message-dispatch.md` §Decider) を参照する。コマンド・成功時イベント・事前条件違反エラーの対応は論理モデルが一次ソース。

主要コマンドと発行 events:

| コマンド | 事前条件 (state) | 成功時イベント | 事前条件違反 |
|---|---|---|---|
| Receive(...) | NoDispatch | MessageDispatchReceived(...) | AlreadyReceived |
| StartValidating | Received | MessageDispatchValidationStarted | InvalidStateForCommand |
| Reject(reason) | Validating | MessageDispatchRejected(reason) | InvalidStateForCommand |
| StartExpansion | Validating | MessageDispatchExpansionStarted | InvalidStateForCommand |
| CompleteExpansion | Expanding | MessageDispatchExpanded(intendedCount) | InvalidStateForCommand |
| RecordMessageOutcome(newStatus) | Expanded / Cancelled (非終端 Message が残っている場合) | MessageDispatchCounterUpdated(newCounters) と (counters.isComplete() なら) 追加で MessageDispatchCompleted | InvalidStateForCommand |
| Cancel(reason) | 非終端 (Received / Validating / Expanding / Expanded) | MessageDispatchCancelled(reason) | InvalidStateForCommand |
| Complete | Expanded かつ counters.isComplete() = true | MessageDispatchCompleted | InvalidStateForCommand |

events の Published Language schema は `events.md` を参照。

# 不変条件

論理モデル準拠の不変条件を本 BC でも保持する。

- `requestIdentity` は全 MessageDispatch にわたって一意 (同一の caller × idempotencyKey による重複送信を排除)
- `payload` が `TemplateBound` のとき、`intendedAddresses` のチャネル種別は 1 種類に統一されており、参照先 Template の `channel` と一致する
- `payload` が `TemplateBound` のとき、`values` 内に同一 `name` が 2 つ以上存在しない
- `payload` が `TemplateBound` のとき、参照先 Template の必須変数すべてに対応する `values` が存在する
- 受領時の `intendedAddresses` は 1 件以上
- `Cancellation.cancelledAt` は所属する `MessageDispatch.received.timeline.createdAt` 以降の時刻
- `ExpandedCounters` は `total = succeeded + failed + filtered + inFlight` を構築時に保証
- `CompletedCounters` は `total = succeeded + failed + filtered` を構築時に保証 (inFlight フィールド自体が存在しない)

# 他 BC モデルとの関係

本集約のフィールドが参照する他 BC のモデルは、本 BC では ACL 経由 snapshot として扱う。

| フィールド | 参照先 | 本 BC での扱い |
|---|---|---|
| `RequestIdentity.caller` | CallerIdentifier (CallerManagement BC) | Shared Kernel の `Identifier` 基底のみ共有。Active 状態判定や WebhookSigningSecret ハッシュ照合は `caller-snapshot.md` を介して行う |
| `DispatchPayload.TemplateBound.template` | TemplateIdentifier (TemplateManagement BC) | Shared Kernel の `Identifier` 基底のみ共有。Active 状態判定 / variables 整合性検証 / channel 整合性検証は `template-snapshot.md` を介して行う |

> 注: snapshot 値は `crier-{他BC}-events` のみから派生する。`crier-{他BC}-domain` を本 BC が import することは ADR-010 §10-5 で禁止されている。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| MessageDispatchIdentifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |
| timeline フィールド / cancelledAt / lastAggregatedAt | `Instant` / `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |
| intendedAddresses のチャネル種別、template との整合性検証 | `Channel` (`../_shared-kernel/channel.md`) |
| 各 VO の `from` ファクトリの入力検証 | `ValidationError` (`../_shared-kernel/validation-error.md`) |

# 関連

- 論理モデル: `../../domains/message-dispatch.md` (一次ソース)
- 関連 events: `events.md`
- 関連 repositories: `repositories.md`
- 関連 snapshot: `caller-snapshot.md` / `template-snapshot.md`
- 関連 ACL: `acl.md` (Delivery BC events からの RecordMessageOutcome 翻訳)
- ADR-009 §9-7: `caller-dispatch-api` / `dispatch-validation-expansion-service` / `dispatch-counter-update-subscriber` のサービス定義
- ADR-010 §10-2: BC ごとモデル独立 (本 BC は論理モデル一致)
