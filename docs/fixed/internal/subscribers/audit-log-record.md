# AuditLogger

## 概要

すべてのドメインイベントを購読し、PII (個人識別情報) をマスクした上で監査ログストアに append-only で永続化する Subscriber。
GDPR・コンプライアンス対応として「いつ・誰が・どの宛先に・どんな内容を送信したか」を追跡可能にする。
監査ログは集計・調査用の二次データソースとして利用され、本番系の挙動には影響しない (read-only consumer)。

## 種別

監査・コンプライアンス

## 購読イベント

すべての DomainEvent (全 BC events を横断的に購読、WebhookIngestion BC の正規化 events を含む)。

| イベントカテゴリ | 含まれる variant |
| - | - |
| Message 系 (Delivery BC) | MessageInitialized / MessageRejected / MessageSuppressed / MessageOptedOut / MessageThrottled / MessageScheduled / MessageRetryScheduled / MessageEnqueued / MessageDispatchingStarted / MessageAttemptRecorded / MessageDelivered / MessageRead / MessageClicked / MessageBounced / MessageCancelled |
| MessageDispatch 系 (Dispatch BC) | MessageDispatchReceived / MessageDispatchValidationStarted / MessageDispatchRejected / MessageDispatchExpansionStarted / MessageDispatchExpanded / MessageDispatchCancelled / MessageDispatchCounterUpdated / MessageDispatchCompleted |
| Caller 系 (CallerManagement BC) | CallerRegistered / CallerSuspended / CallerResumed / CallerRevoked / CallerArchived / CallerPiiPurged / CallerWebhookConfigured / CallerWebhookCleared / CallerWebhookSecretRotated |
| Template 系 (TemplateManagement BC) | TemplateCreated / TemplateVariableAdded / TemplateVariableRemoved / TemplateVariableUpdated / TemplateActivated / TemplateArchived / TemplateRevertedToDraft |
| SuppressionList 系 (SuppressionAndOptOut BC) | SuppressionListInitialized / SuppressionEntryAdded / SuppressionListArchived / SuppressionEntryPurged |
| OptOutList 系 (SuppressionAndOptOut BC) | OptOutListInitialized / OptOutEntryAdded / OptOutListArchived / OptOutEntryPurged |
| WebhookIngestion 正規化 events (WebhookIngestion BC) | EmailDelivered / EmailBounced / EmailOpened / EmailClicked / EmailSpamReported / SmsDelivered / SmsBounced |

> 注: ADR-012 §12-2 で論理モデル準拠 `CallerRegistered` に統一済み。CallerManagement BC の Published Language 名は論理モデル `domains/events.md` の `CallerRegistered` と一致する (`bounded-contexts/caller-management/events.md` 参照)。本 Subscriber は BC の Published Language 名 (envelope `eventType` 値) で event を識別する。

> 注: TemplateManagement BC の Published Language は ADR-011 §11-5 により `TemplateCreated` (旧 `TemplateInitialized` を rename) + TemplateVariable 系 3 variant (`TemplateVariableAdded` / `TemplateVariableRemoved` / `TemplateVariableUpdated`) + 既存 3 variant (`TemplateActivated` / `TemplateArchived` / `TemplateRevertedToDraft`) の合計 7 variant で確定 (`bounded-contexts/template-management/events.md` 参照)。本 Subscriber は 7 variant すべてを購読し、監査ログに記録する。

## 入力 (Event Payload)

任意の DomainEvent variant。共通フィールド:

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キー (重複検出に用いる) |
| aggregateIdentifier | 集約識別子 | (集約ごとに異なる) | |
| occurredAt | 発生時刻 | 日時 | UTC |
| eventVersion | イベントバージョン | 整数 | スキーマ進化対応 |
| (variant 固有 payload) | | | event 種別ごと |

## 副作用

- 監査ログストアに `AuditLogEntry` を append-only で書き込む。
- PII マスキングを適用してから書き込む (個別ルールは下記参照)。

### マスキングルール

| 対象フィールド | マスキング処理 |
| - | - |
| `Address` (EmailAddress / SMSPhoneNumber / FCMToken / APNsToken / LineRecipient / SlackRecipient 等) | `Address.masked()` を適用 (例: `a***@e***.com`、`+81***1234`、`***`) |
| `Content` の本文 (htmlBody / plainBody / body / text) | 本文は保存せず、`bodyLength` のみ集計値として記録 |
| `Sender.replyTo` / `Sender.emailAddress` 等 | Address と同様にマスク |
| `TemplateVariableValue.value` | 値は保存せず、`name` のみ記録 |
| `webhookSigningSecret` / トークン類 | 完全マスク (`***`) |
| `idempotencyKey` | 完全保持 (Caller スコープ内の追跡に必要) |
| `requestIdentity.caller` (CallerIdentifier) | 完全保持 |
| event.eventIdentifier / occurredAt / aggregateIdentifier | 完全保持 |

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as AuditLogger
    participant Mask as MaskingPolicy
    participant Store as AuditLogStore

    Sub->>Sub: handle(event) = true (常に購読)
    Sub->>Mask: applyMasking(event)
    Mask-->>Sub: maskedPayload
    Sub->>Sub: AuditLogEntry を構築 (eventIdentifier, eventType, aggregateIdentifier, occurredAt, callerIdentifier (0..1), maskedPayload)
    Sub->>Store: append(auditLogEntry)
    Store-->>Sub: 成功
```

### 詳細ステップ

1. Pub/Sub message を受信 (フィルタなし、全イベント購読)
2. event variant を識別し、必要に応じて Caller を解決 (Message 系は Message → Dispatch → Caller)
3. `MaskingPolicy.applyMasking(event)` でマスク済み payload を生成
4. `AuditLogEntry` を構築:
   - `eventIdentifier` (冪等性キー)
   - `eventType` (variant 名)
   - `aggregateIdentifier`
   - `aggregateType` (Message / MessageDispatch / Caller / Template / SuppressionList / OptOutList。WebhookIngestion 正規化 events は集約を持たないため `aggregateType` は WebhookIngestion BC の payload 規約に従う)
   - `callerIdentifier` (解決可能な場合)
   - `occurredAt`
   - `recordedAt` (現在時刻)
   - `payload` (マスク済み JSON)
5. `AuditLogStore.append(auditLogEntry)` で書き込み
6. 成功 → ack

## 代替シナリオ

### Caller 解決失敗

- **発生条件**: Message 系 event で `dispatch` フィールドが取得できない (Message events 未到着の eventual consistency 中)
- **動作**: `callerIdentifier = null` で AuditLogEntry を書き込み、警告ログを記録
- **結果**: 後続の集計クエリで Caller フィルタが機能しないが、event 自体は監査ログに残る

### AuditLogStore 書き込み失敗 (一時的)

- **発生条件**: ステップ 5 で書き込みエラー (Cloud Logging API レート制限、ネットワークエラー等)
- **動作**: nack して Pub/Sub の retry に委ねる
- **結果**: 試行上限内なら後続 retry で永続化

### AuditLogStore 書き込み失敗 (永続的)

- **発生条件**: ステップ 5 でリトライ上限超過
- **動作**: DLQ に退避 + **即時アラート** (重要度: 高、監査ログ欠損は許容しない)
- **結果**: オペレータが手動で再投入、または DLQ から復元

## 冪等性

- `eventIdentifier` を AuditLogEntry の主キーまたは UNIQUE 制約として扱う。
- 同一 event を複数回受信しても、AuditLogStore 側で重複行を排除する (UPSERT またはユニーク制約違反を ignore)。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| 一時的書き込みエラー | Pub/Sub の自動 retry |
| 永続的書き込みエラー (DLQ 退避) | **即時アラート** (重要度: 高) |
| マスキング処理エラー | event を audit log に「マスキング失敗」フラグ付きで記録、運用フィードバックで MaskingPolicy を更新 |
| Caller 解決失敗 | `callerIdentifier = null` で記録、警告ログ |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| EventStore | `MessageEventStore` | `load` (Caller 解決時のみ) | Message → Dispatch → Caller の解決 |
| EventStore | `MessageDispatchEventStore` | `load` (Caller 解決時のみ) | Dispatch → Caller の解決 |
| ValueObject | `MaskingPolicy` | `applyMasking` | PII マスク済み payload を生成 |
| AuditLogStore | (port) | `append` | 監査ログへの append-only 書き込み |

## 発行ドメインイベント

なし (本 Subscriber は外部 I/O のみで、ドメインイベントは発行しない)。

## 備考

- 監査ログの永続化先 (Cloud Logging / BigQuery) は ADR-001 で別 ADR とした。MVP では Cloud Logging へ structured log として出力し、BigQuery へのエクスポートは後続 ADR で確定する。
- 保持期間はコンプライアンスポリシーに従う (Caller 別の保持期間設定は将来拡張)。
- マスキング処理は `MaskingPolicy` 値オブジェクトに集約し、ルールの追加・変更が一箇所で完結するようにする。
- 大量配信時の AuditLogger の負荷を軽減するため、Pub/Sub subscription の concurrency 設定と AuditLogStore のバッチ書き込み (Cloud Logging の batch API / BigQuery streaming insert) を運用フィードバックで調整する。
- 監査ログは EventStore とは独立した二次ストアであり、EventStore の events を直接利用するクエリでは PII マスクが効かない。監査ログ参照は AuditLogStore 経由に限定する運用ルールを敷く。
