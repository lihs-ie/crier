# Dispatch BC

# コンテキスト

Caller から受領した通知送信指示 (MessageDispatch) を集約として表現し、受領 → 検証 → 展開 → 集計 → 完了 のライフサイクルを管理する Bounded Context。
1 件の送信指示を 1 件以上の Message に展開する責務を持ち、Caller への冪等性保証 (`RequestIdentity` 一意性)、全体キャンセル、配信集計の単位として機能する。

本 BC は Caller / Template の権威集約は所有しない。Caller の Active 状態判定や Template の存在・variables 整合性検証は、CallerManagement BC / TemplateManagement BC からの ACL 経由参照 (`caller-snapshot.md` / `template-snapshot.md`) で実現する。

# 含む集約

| 集約 | 責務 | 設計書 |
|---|---|---|
| MessageDispatch | 送信指示の受領・検証・展開・全体キャンセル・配信集計 (Decider パターン、Pure Event Sourcing) | `message-dispatch.md` |

# 対応ユースケース

| UC | アクター | 操作 | 一次ソース |
|---|---|---|---|
| message-dispatch | Caller | 送信指示の新規受領 (NoDispatch → Received) | `../../use-cases/message-dispatch.md` |
| get-dispatch | Caller | 送信指示の状態照会 (read-only) | `../../use-cases/get-dispatch.md` |
| search-dispatches | Caller | 自身の送信指示の検索 (read-only) | `../../use-cases/search-dispatches.md` |
| cancel-dispatch | Caller | 送信指示の全体キャンセル (非終端 → Cancelled) | `../../use-cases/cancel-dispatch.md` |
| validate-dispatch | (内部) | 受領済み送信指示の検証 (Received → Validating / Rejected) | `../../use-cases/validate-dispatch.md` |
| expand-dispatch | (内部) | 検証済み送信指示の Message 展開 (Validating → Expanding → Expanded) | `../../use-cases/expand-dispatch.md` |

# 対応サービス (ADR-013 §13-3、 1 UC / 1 Subscriber = 1 Cloud Run binary)

cabal package `crier-dispatch` の executable stanza として 7 deployable binary を提供する (cabal target: `crier-dispatch:exe:<binary 名>`)。

| binary 名 | 利用者層 | trigger | 役割 | 一次ソース |
|---|---|---|---|---|
| `crier-dispatch-uc-message-dispatch` | Caller | HTTP (PSC + IAM) | POST /dispatches (送信指示新規受領、 NoDispatch → Received) | UC: `../../use-cases/message-dispatch.md` |
| `crier-dispatch-uc-get-dispatch` | Caller | HTTP (PSC + IAM) | GET /dispatches/{id} (詳細照会、 read-only) | UC: `../../use-cases/get-dispatch.md` |
| `crier-dispatch-uc-search-dispatches` | Caller | HTTP (PSC + IAM) | GET /dispatches (Caller 自身の送信指示検索、 read-only) | UC: `../../use-cases/search-dispatches.md` |
| `crier-dispatch-uc-cancel-dispatch` | Caller | HTTP (PSC + IAM) | POST /dispatches/{id}/cancel (全体キャンセル、 非終端 → Cancelled) | UC: `../../use-cases/cancel-dispatch.md` |
| `crier-dispatch-uc-validate-dispatch` | (内部) | Pub/Sub `domain-events` 購読 | `MessageDispatchReceived` を受け検証 (Received → Validating / Rejected) | UC: `../../use-cases/validate-dispatch.md` |
| `crier-dispatch-uc-expand-dispatch` | (内部) | Pub/Sub `domain-events` 購読 | Validating 後 Message 展開 (Validating → Expanding → Expanded) | UC: `../../use-cases/expand-dispatch.md` |
| `crier-dispatch-sub-dispatch-counter-update` | (内部) | Pub/Sub `domain-events` 購読 | Delivery BC Message 状態遷移イベントを `MessageDispatch.RecordMessageOutcome` へ翻訳し counters を更新 | Subscriber: `../../subscribers/dispatch-counter-update.md` |

> **Note**: 旧 ADR-009 §9-7 の `caller-dispatch-api` (4 UC を 1 サービスで host) / `dispatch-validation-expansion-service` (2 UC を 1 サービスで host) / `dispatch-counter-update-subscriber` (旧: 独立 cabal package) は ADR-013 §13-3 で 1 UC / 1 Sub = 1 binary に再構成済み。 deployable Cloud Run service 数は 3 → 7 に増加するが、 全て同一 `crier-dispatch.cabal` 内の executable stanza として定義されるため cabal package 数は 1 のまま。

# 対応 Subscriber

本 BC は他 BC events を購読する Subscriber を 1 種持つ。

| Subscriber | 購読対象 BC | 役割 | 一次ソース |
|---|---|---|---|
| `dispatch-counter-update-subscriber` | Delivery BC | Message 状態遷移イベントを `MessageDispatch.RecordMessageOutcome` コマンドへ翻訳し、counters を eventual consistency で更新 | `../../subscribers/dispatch-counter-update.md` |

本 BC が発行する events は以下の横断 Subscriber および他 BC Subscriber が購読する。

- `audit-log-record-subscriber` (横断インフラ層、全 BC events を監査ログに記録)
- `caller-webhook-notify-subscriber` (CallerManagement BC、`MessageDispatchExpanded` / `MessageDispatchRejected` / `MessageDispatchCancelled` / `MessageDispatchCompleted` を Caller の Webhook URL へ通知)
- `message-cascade-cancel-subscriber` (Delivery BC、`MessageDispatchCancelled` を受け配下 Message を Cancel に伝搬)

これらは送信側 (本 BC) の Published Language を購読する側であり、本 BC の `acl.md` の対象ではない。

# Published Language (本 BC が公開する events)

| Event | 発生条件 | 主な購読側 |
|---|---|---|
| MessageDispatchReceived | NoDispatch → Received (新規受領) | audit-log-record-subscriber, dispatch-validation-expansion-service |
| MessageDispatchValidationStarted | Received → Validating | audit-log-record-subscriber |
| MessageDispatchRejected | Validating → Rejected (検証失敗) | audit-log-record-subscriber, caller-webhook-notify-subscriber |
| MessageDispatchExpansionStarted | Validating → Expanding | audit-log-record-subscriber |
| MessageDispatchExpanded | Expanding → Expanded | audit-log-record-subscriber, caller-webhook-notify-subscriber |
| MessageDispatchCancelled | 非終端 → Cancelled | audit-log-record-subscriber, caller-webhook-notify-subscriber, message-cascade-cancel-subscriber |
| MessageDispatchCounterUpdated | counters の更新 | audit-log-record-subscriber |
| MessageDispatchCompleted | Expanded → Completed (inFlight = 0 到達) | audit-log-record-subscriber, caller-webhook-notify-subscriber |

詳細は `events.md` を参照。

# 論理モデルとの関係

本 BC の MessageDispatch 集約は論理モデル (`../../domains/message-dispatch.md`) と一致する。差分なし。本 BC は論理モデルをそのまま実装し、独自表現は持たない。論理モデル更新時は本 BC の `message-dispatch.md` を同 PR で更新する。

CallerIdentifier / TemplateIdentifier 等、他 BC の集約に関する型は本 BC では「ACL 経由 snapshot」として最小情報のみを取り扱う。詳細は `caller-snapshot.md` / `template-snapshot.md` を参照。

# 関連 ADR

- ADR-001 (受付サービス / 検証展開サービス / Outbox / Pub/Sub の基盤構成、優先度別トピックルーティング)
- ADR-009 §9-7 (BC × 利用者層の両軸乗積、本 BC のサービス棚卸し: `caller-dispatch-api` / `dispatch-validation-expansion-service` / `dispatch-counter-update-subscriber` の 3 サービス)
- ADR-010 §10-2 (BC ごとモデル独立、本 BC は論理モデル一致だが独立 cabal package `crier-dispatch-domain` として実装)
- ADR-010 §10-3 (Shared Kernel の範囲)
- ADR-010 §10-4 (Published Language + 受信 BC ACL ルール)
- ADR-010 §10-5 (依存方向ルール: `送信BC.events ← 受信BC.acl ← 受信BC.domain`)

# Shared Kernel 利用

本 BC は以下の Shared Kernel 型を利用する。

| 利用箇所 | Shared Kernel 型 | 一次ソース |
|---|---|---|
| MessageDispatchIdentifier の基底 | `Identifier` | `../_shared-kernel/identifier.md` |
| timeline / occurredAt / cancelledAt フィールド | `Instant` / `Timeline` | `../_shared-kernel/instant-and-timeline.md` |
| 宛先のチャネル種別、template との整合性検証 | `Channel` | `../_shared-kernel/channel.md` |
| 入力検証エラー (`IdempotencyKey.from` / `MessageDispatchIdentifier.from` / `ExpandedCounters.from` 等) | `ValidationError` | `../_shared-kernel/validation-error.md` |

`I18nMap` / `Language` は MessageDispatch 集約の直接フィールドには登場しないため本 BC では使用しない (Template snapshot 経由で間接的に参照される場合があるが、その場合も snapshot 内では検証用の variables 定義のみを保持し、本文 (I18nMap) は持たない)。

# 他 BC からの参照モデル (snapshot)

本 BC は以下の他 BC モデルを ACL 経由 snapshot として保持する。snapshot は対応する送信側 BC の events からの射影であり、権威集約は他 BC が所有する。

| snapshot | 元 BC | 用途 | 設計書 |
|---|---|---|---|
| Caller snapshot | CallerManagement BC | 送信権限判定 (Active 状態フラグ + WebhookSigningSecret ハッシュ) | `caller-snapshot.md` |
| Template snapshot | TemplateManagement BC | template-binding 検証 (variables / channel の整合性) | `template-snapshot.md` |

# ファイル構成

```
dispatch/
├── README.md            本ファイル
├── message-dispatch.md  MessageDispatch 集約
├── caller-snapshot.md   CallerManagement BC からの ACL 経由参照モデル
├── template-snapshot.md TemplateManagement BC からの ACL 経由参照モデル
├── events.md            Published Language
├── acl.md               Delivery BC events を本 BC モデルへ翻訳
└── repositories.md      MessageDispatchEventStore / MessageDispatchReadRepository port
```
