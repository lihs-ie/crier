# 内部 ACL (Anti-Corruption Layer)

# コンテキスト

- 本 BC が他 BC events を受信し、自 BC モデルへ翻訳するルールを定義する
- ADR-010 §10-4 の依存方向 `送信BC.events ← 受信BC.acl ← 受信BC.domain` を踏襲する
- 本ファイルは Delivery BC が購読側となる経路のみを扱う。本 BC の Published Language (events) は `events.md` を参照
- BC 跨ぎ Subscriber が本 BC に帰属する場合 (`message-cascade-cancel-subscriber`)、当該 Subscriber は他 BC events を購読し本 BC モデル (Message 集約) に変換する

# 購読対象 events と翻訳ルール

## Dispatch BC events の購読

> 本節の翻訳ルールは ADR-011 §11-1 ケース A を根拠とする。Dispatch BC は本 BC の `MessageEventStore` に直接 append しない。代わりに本 BC 内 Subscriber (`message-enqueue-subscriber`) が Dispatch BC events (`MessageDispatchExpanded`) を購読し、本 BC の MessageEventStore へ `MessageInitialized` を append する経路に統一する (ADR-010 §10-5 の依存方向ルール `送信BC.events ← 受信BC.acl ← 受信BC.domain` を遵守)。

### MessageDispatchExpanded

> 本節の翻訳ルールは ADR-012 §12-1 を根拠とする。`MessageDispatchExpanded` の payload は `messageIdentifiers: [MessageIdentifier]` のみに軽量化され、Message の仕様 (channel / sender / address / content / templateBinding / schedule) は Dispatch BC の `MessageDispatchReadRepository.findExpandedMessageSpec` を Cloud Run IAM 経由で個別取得する経路に分離される。

Dispatch BC が `MessageDispatch.Expand` コマンドを処理し展開を完了した際に発行される event。本 BC の `message-enqueue-subscriber` がこれを購読し、event payload の `messageIdentifiers` を取り出して各 `messageIdentifier` について Dispatch BC の `MessageDispatchReadRepository.findExpandedMessageSpec` を Cloud Run IAM 認証経由で呼び出し、取得した個別 Message 仕様を引数に本 BC の `MessageEventStore` へ `MessageInitialized` を 1 件ずつ append する。Dispatch BC は本 BC の domain / infra package を import せず、本 event を Published Language として publish するのみ。

ADR-009 §9-7 / ADR-011 §11-1 ケース A / ADR-012 §12-1 の構造に従い、本 BC の Subscriber が翻訳責務を担う。本 BC 側の ACL は `MessageDispatchExpanded.payload.messageIdentifiers` の schema を購読契約として固定し、Message 仕様の取得は Dispatch BC の Read Repository 経由で行う。append 時の `MessageInitialized` payload 構造は `events.md` で定義する。

| Dispatch BC 入力 (event payload) | 本 BC への翻訳 | 備考 |
| - | - | - |
| MessageDispatchExpanded(messageDispatchIdentifier, messageIdentifiers) (Dispatch BC events) | `messageIdentifiers` の各要素について Dispatch BC の `MessageDispatchReadRepository.findExpandedMessageSpec(messageDispatchIdentifier, messageIdentifier)` を Cloud Run IAM 認証経由で呼び出し、取得した `ExpandedMessageSpec` を引数に本 BC の `MessageEventStore.appends` で `MessageInitialized(message)` を append | 本 BC の `message-enqueue-subscriber` が直接 append。Dispatch BC は本 BC の EventStore に依存しない (ADR-012 §12-1) |
| `ExpandedMessageSpec` の DispatchPayload 派生フィールド | 各 Message の `sender` / `address` / `content` / `template` / `retryPolicy` をそのまま転記 | チャネル整合性 (`channel = sender.channel = address.channel = content.channel`) を保証する責務は Dispatch BC の expansion service にある (event 発行時点で確定済み) |
| `ExpandedMessageSpec.address` | 各 Message の `address` を 1 件ずつ割り当てる | `messageIdentifiers` の件数 = 生成 Message 件数 |
| `ExpandedMessageSpec.schedule` | 該当時は Message 生成直後に `Schedule` コマンドを発行し `Scheduled` 状態へ遷移させる (本 BC の `message-enqueue-subscriber` が担当、後述) | |

> 注: Dispatch BC 側は本 BC の Message 集約定義 (`message.md`) および本 BC events (`events.md`) のみを Published Language として参照する。本 BC の `domain` / `infra` package は他 BC から import 禁止 (ADR-010 §10-5)。Dispatch BC が本 BC の `MessageEventStore` に直接 append する旧設計は ADR-011 §11-1 ケース A により破棄。`expandedMessages` を payload に含めていた経緯は ADR-012 §12-1 の payload size 軽量化に伴い `messageIdentifiers` のみに変更済み。

### MessageDispatchCancelled

Dispatch BC が `MessageDispatch.Cancel` コマンドを処理し全体キャンセルを記録した際に発行される event。本 BC の `message-cascade-cancel-subscriber` がこれを購読し、配下の非終端 Message に対して `Cancel` コマンドを発行する。

| Dispatch BC 入力 (event payload) | 本 BC への翻訳 | 備考 |
| - | - | - |
| dispatchIdentifier: MessageDispatchIdentifier | `MessageReadRepository.search(Criteria { dispatch: dispatchIdentifier, phase: 非終端 variant のリスト })` で配下 Message を列挙 | chunked batch でページング |
| reason: CancellationReason (0..1) | 本 BC では受信のみ。Message 集約の `Cancel` コマンドに reason は含めない (本 BC の Cancel は MessageDispatch 連鎖の単純な状態遷移) | reason は audit-log-record-subscriber が監査ログに記録 |
| occurredAt | event の `occurredAt` を冪等性キーの一部として利用 | |

翻訳後の本 BC コマンド:

| 翻訳結果 (本 BC コマンド) | 発行 events |
| - | - |
| 各 非終端 Message に対し `Cancel` (Decider 事前条件「非終端 state」を満たすもの) | `MessageCancelled` |
| 既に終端の Message は skip (Decider が `InvalidStateForCommand` を返却) | (なし) |

詳細フローは `../../subscribers/message-cascade-cancel.md` および `../../use-cases/handle-provider-webhook.md` のキャンセル経路を参照。

## WebhookIngestion BC events の購読

WebhookIngestion BC は外部プロバイダ (SendGrid / Plivo) の payload を内部正規化 events として `email-webhook-events` / `sms-webhook-events` トピックに publish する。本 BC は handler subscriber を経由してこれを Message 集約のコマンドに翻訳する。

ADR-009 §9-7 の配置では `email-webhook-handler-subscriber` / `sms-webhook-handler-subscriber` は WebhookIngestion BC に帰属するが、これらは本 BC の Message 集約に対するコマンドを発行するため、本 BC の Message Decider 仕様 (コマンド受け口) との契約を本 ACL で定義する。

### email-webhook-events

`email-webhook-handler-subscriber` (WebhookIngestion BC) が購読し、本 BC の Message 集約にコマンドを発行する。

| WebhookIngestion BC 入力 (eventType) | 本 BC コマンド | 発行 events |
| - | - | - |
| Delivered | `MarkAsDelivered(at = occurredAt)` | MessageDelivered(at) |
| Bounced | `MarkAsBounced(at = occurredAt)` | MessageBounced(at) |
| SpamReport | (本 BC コマンドなし、SuppressionAndOptOut BC へ翻訳) | (なし) |
| Opened | `MarkAsRead(at = occurredAt)` | MessageRead(at) |
| Clicked | `MarkAsClicked(at = occurredAt)` | MessageClicked(at) |

翻訳時の前提:
- `messageIdentifier` で MessageEventStore.load → evolve で state 復元
- `state.channel = Email` を確認 (不一致なら ack して終了)
- Decider が `InvalidStateForCommand` を返した場合は重複処理として ack 終了 (Pub/Sub at-least-once 配信を吸収)

### sms-webhook-events

`sms-webhook-handler-subscriber` (WebhookIngestion BC) が購読し、本 BC の Message 集約にコマンドを発行する。

| WebhookIngestion BC 入力 (eventType) | 本 BC コマンド | 発行 events |
| - | - | - |
| Delivered | `MarkAsDelivered(at = occurredAt)` | MessageDelivered(at) |
| Undelivered | `MarkAsBounced(at = occurredAt)` | MessageBounced(at) |
| Failed | `MarkAsBounced(at = occurredAt)` | MessageBounced(at) |

翻訳時の前提:
- `messageIdentifier` で MessageEventStore.load → evolve で state 復元
- `state.channel = SMS` を確認 (不一致なら ack して終了)
- Decider が `InvalidStateForCommand` を返した場合は重複処理として ack 終了

詳細は `../../use-cases/handle-provider-webhook.md` を参照。

## CallerManagement BC events の購読 (CallerSnapshot 構築)

本 BC は `caller-snapshot.md` で定義した `CallerSnapshot` を保持し、CallerManagement BC events を射影する。射影は本 BC の ACL モジュールが行い、結果を本 BC の Caller snapshot ReadModel に書き込む (実装は infra 層)。

| CallerManagement BC 入力 (event) | 本 BC への翻訳 (snapshot 反映) |
| - | - |
| CallerRegistered(serviceAccountEmail, webhook) | snapshot を新規生成、`isActive = true`。本 BC は `serviceAccountEmail` / `webhook` を保持しない |
| CallerSuspended(reason?) | `isActive = false`。reason は本 BC では保持しない |
| CallerResumed | `isActive = true` |
| CallerRevoked | `isActive = false` |
| CallerArchived(source) | `isActive = false`。source は本 BC では保持しない |
| CallerPiiPurged(purgeReason) | snapshot 状態は変更しない (本 BC は PII を保持しないため) |
| CallerWebhookConfigured / CallerWebhookCleared / CallerWebhookSecretRotated | snapshot 状態は変更しない (本 BC は Webhook 設定を保持しないため) |

snapshot の利用箇所は `caller-snapshot.md` §用途を参照。

# 翻訳の責務境界

| 責務 | 配置 |
|---|---|
| Dispatch BC events のスキーマ固定 | Dispatch BC の `events.md` (Published Language) |
| Dispatch BC events を本 BC モデルに翻訳 | 本 BC の `acl/` モジュール (cabal package `crier-delivery-acl`) |
| WebhookIngestion BC events のスキーマ固定 | WebhookIngestion BC の `normalized-events.md` (Published Language) |
| WebhookIngestion BC events を Message コマンドに翻訳 | WebhookIngestion BC の handler subscriber (本 BC の Message Decider に対するコマンド発行はクライアント呼出として扱う) |
| 外部プロバイダ payload (SendGrid / Plivo) の正規化 | WebhookIngestion BC の `acl.md` および `email-webhook-payload.md` / `sms-webhook-payload.md` (外部 ACL) |
| CallerManagement BC events を CallerSnapshot に翻訳 | 本 BC の `acl/` モジュール |
| 互換性破壊検出 | 本 BC の `acl/` モジュールのテスト (送信側 events スキーマ変更時にテストが失敗する設計) |

# 関連

- ADR-009 §9-7: BC × 利用者層のサービス分解 (本 BC は 8 サービス、Subscriber は 3 種)
- ADR-010 §10-4: ACL 配置ルール
- ADR-010 §10-5: パッケージレイアウトと依存方向ルール (`crier-delivery-acl` の依存可能 / 禁止)
- ADR-012 §12-1: `MessageDispatchExpanded` payload 軽量化 (`messageIdentifiers` のみ) と `MessageDispatchReadRepository.findExpandedMessageSpec` 経由の Message 仕様取得経路
- ADR-012 §12-2: CallerManagement BC events 翻訳節の `CallerRegistered` (旧 `CallerInitialized` を rename) は ADR-012 §12-2 で論理モデル準拠に統一済み
- 本 BC の集約定義: `message.md`
- 本 BC の Published Language: `events.md`
- 本 BC が保持する snapshot: `caller-snapshot.md`
- Dispatch BC events: `../dispatch/events.md`
- CallerManagement BC events: `../caller-management/events.md`
- WebhookIngestion BC normalized events: `../webhook-ingestion/normalized-events.md`
