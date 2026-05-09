# コンテキスト

- ドメインイベント Subscriber

本ドキュメントは crier のドメインイベント (events.md 参照) を購読する Subscriber を定義する。
すべての Subscriber は **Domain Service** としてドメイン層に配置され、購読イベント・副作用の意味・失敗時挙動をドメインルールとして明示する。
実装の詳細 (HTTP クライアント、ログストレージ等) は Infrastructure 層が担う。

# 設計方針

- **非同期配信**: すべての Subscriber はイベント発生と分離された非同期パイプラインで実行される
- **At-least-once delivery**: イベントは少なくとも 1 回配信される。Subscriber は冪等性を `EventIdentifier` で確保
- **失敗時のリトライ**: dead-letter queue (DLQ) への退避を最終手段とする
- **集約間整合性は eventual**: Subscriber が他集約にコマンドを発行することで遅延整合性を実現

# Domain Service

## MessageEnqueuer

個別 Message のライフサイクル開始を担う Subscriber。MessageInitialized を受領したのち SuppressionList / OptedOut / Schedule を判定し、適切なコマンド (Suppress / OptOut / Schedule / Enqueue のいずれか) を発行する。リトライ経路では MessageRetryScheduled も購読し、`nextRetryAt` まで Pub/Sub の ack を遅延した上で Enqueue を発行する。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (個別 Message のライフサイクル開始) |
| 購読イベント | `MessageInitialized` / `MessageRetryScheduled` |
| 副作用 (MessageInitialized 時) | SuppressionList / OptOut の判定後、`Suppress` / `OptOut` / `Schedule` / `Enqueue` のいずれか 1 つのコマンドを発行 |
| 副作用 (MessageRetryScheduled 時) | `event.nextRetryAt` を判定し、未来時刻なら ackDeadline 延長または nack で再配送。到達後に `Enqueue` コマンドを発行 |
| 失敗時挙動 | リトライ。永続失敗時は DLQ |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | event が `MessageInitialized` または `MessageRetryScheduled` のとき true |
| handle | event: MessageEvent | MessageCommand[] | コマンド | event は購読対象 | 適切なコマンド 1 件を返す | MessageInitialized 時は SuppressionList / OptOut 判定の結果に応じたコマンドを返し、MessageRetryScheduled 時は Enqueue を返す |

## MessageRetrier

個別 Message が一過性失敗 (TransientlyFailed) に到達した際、`RetryPolicy` に基づいて nextRetryAt を計算し、Retry コマンドを発行する Subscriber。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (リトライスケジュール) |
| 購読イベント | `MessageAttemptRecorded` (nextStatus が `TransientlyFailed` の場合のみ) |
| 副作用 | `Retry(nextRetryAt)` コマンドを発行。`nextRetryAt = retryPolicy.nextRetryAt(currentAttempt, lastAttemptAt)` で算出 |
| 失敗時挙動 | リトライ。永続失敗時は DLQ |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | event が `MessageAttemptRecorded` かつ `nextStatus = TransientlyFailed` のとき true |
| handle | event: MessageAttemptRecorded | MessageCommand[] | コマンド | event は購読対象 | `Retry(nextRetryAt)` コマンド 1 件を返す | nextRetryAt は retryPolicy.nextRetryAt から算出 |

## DispatchCounterUpdater

集約間整合性のための内部 Subscriber。Message のイベントを購読し、対応する MessageDispatch に集計更新コマンドを発行する。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (集約間整合性) |
| 購読イベント | `MessageRejected` / `MessageSuppressed` / `MessageOptedOut` / `MessageScheduled` / `MessageDelivered` / `MessageBounced` / `MessageCancelled` / `MessageAttemptRecorded` (nextStatus が `Sent` / `Failed` / `Exhausted` の場合のみ) |
| 副作用 | 該当 Message の `dispatch` (MessageDispatchIdentifier) に対して `RecordMessageOutcome(newStatus)` コマンドを発行 |
| newStatus の決定 | イベント種別から DeliveryStatus を導出 (例: MessageDelivered → Delivered、MessageAttemptRecorded → nextStatus) |
| 失敗時挙動 | リトライ (eventual consistency 前提)。最大試行超過で DLQ |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | 購読対象イベントか判定 |
| handle | event: MessageEvent | MessageDispatchCommand[] | コマンド | event は購読対象 | RecordMessageOutcome コマンド 1 件を返す (newStatus 算出済み) | 副作用としての他集約コマンドを返す |

## CallerWebhookNotifier

外部の Caller アプリケーションに配信状態を通知する Subscriber。
Caller が予め登録した Webhook エンドポイントへ署名付きで HTTP POST する。

| 項目 | 内容 |
| - | - |
| 種別 | 外部通知 |
| 購読イベント | `MessageDelivered` / `MessageRead` / `MessageClicked` / `MessageBounced` / `MessageAttemptRecorded` (nextStatus が `Failed` / `Exhausted` の場合のみ) / `MessageDispatchExpanded` / `MessageDispatchRejected` / `MessageDispatchCompleted` / `MessageDispatchCancelled` |
| 副作用 | 当該 Caller の登録済み Webhook URL に署名 (HMAC) 付きで HTTP POST |
| ペイロード | event の正規化された JSON 表現 + Caller 用メタデータ (eventIdentifier, occurredAt, aggregateIdentifier) |
| 失敗時挙動 | リトライポリシー適用 (HTTP エラーでリトライ、4xx 系の一部はリトライ非対象)。最大試行超過で DLQ |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | 購読対象イベントか判定 |
| handle | event: DomainEvent | WebhookDeliveryRequest[] | コマンド | event は購読対象 | 該当 Caller への WebhookDeliveryRequest を返す | Webhook 配送指示を返す |

> 注: WebhookDeliveryRequest は HTTP レイヤへの指示を表す値オブジェクト。Caller の Webhook エンドポイント設定は別集約 `CallbackEndpoint` (未定義) を参照。

## SuppressionListUpdater

恒久的な配送失敗 (HardBounce、SpamComplaint) を SuppressionList に自動登録する Subscriber。
これにより、同一宛先への再送信が以降抑制される。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (集約間整合性) |
| 購読イベント | `MessageBounced` (HardBounce のみ反映、SoftBounce は除外する判定が必要) |
| 副作用 | SuppressionList 集約に新規 SuppressionEntry 作成コマンドを発行 |
| 判定ロジック | Bounce が HardBounce か SoftBounce かは Message の最新 DeliveryAttempt の errorCode から判定 (詳細は SuppressionPolicy 値オブジェクトとして将来定義) |
| 失敗時挙動 | リトライ。永続失敗時は operator 通知 (重要度: 中) |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | 購読対象イベントか判定 |
| handle | event: MessageBounced | SuppressionListCommand[] | コマンド | event は購読対象、HardBounce 判定で true | AddSuppressionEntry コマンドを返す | SuppressionList 集約への追加指示を返す |

> 注: SuppressionList 集約の定義は `domains/suppression-list.md` を参照。Caller スコープ確定 (ADR-005 §2) のため、`suppressionListIdentifier` は `(message.dispatch).caller, message.channel` で解決する。

## SuppressionListArchiver

Caller アーカイブと配下 SuppressionList の eventual consistency を担う内部 Subscriber。`CallerArchived` event を購読し、当該 Caller × 各 Channel の Active な SuppressionList 集約に `ArchiveList` コマンドを発行する。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (集約間整合性) |
| 購読イベント | `CallerArchived` (ADR-006 で確定済み) |
| 副作用 | `SuppressionListReadRepository.search(Criteria { caller, phase=Active })` で当該 Caller の Active な SuppressionList を列挙し、各集約に `ArchiveList` コマンドを発行 |
| 検索条件 | `SuppressionListReadRepository.search(Criteria { caller: <event.callerIdentifier>, phase: Active })` |
| 失敗時挙動 | リトライ、永続失敗で DLQ。eventual consistency 前提 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | event が `CallerArchived` のとき true |
| handle | event: CallerArchived | SuppressionListCommand[] | コマンド | event は購読対象 | 当該 Caller の Active な SuppressionList 各々に `ArchiveList` コマンドを返す | 配下 SuppressionList を search で列挙し、それぞれに ArchiveList を発行 |

> 注: 1 Caller あたり最大 6 集約 (Channel 数) のため chunked batch は不要。詳細は `subscribers/suppression-list-archive.md` を参照。

## OptOutListArchiver

Caller アーカイブと配下 OptOutList の eventual consistency を担う内部 Subscriber。`CallerArchived` event を購読し、当該 Caller × 各 Channel の Active な OptOutList 集約に `ArchiveList` コマンドを発行する。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (集約間整合性) |
| 購読イベント | `CallerArchived` (ADR-006 で確定済み) |
| 副作用 | `OptOutListReadRepository.search(Criteria { caller, phase=Active })` で当該 Caller の Active な OptOutList を列挙し、各集約に `ArchiveList` コマンドを発行 |
| 検索条件 | `OptOutListReadRepository.search(Criteria { caller: <event.callerIdentifier>, phase: Active })` |
| 失敗時挙動 | リトライ、永続失敗で DLQ。eventual consistency 前提 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | event が `CallerArchived` のとき true |
| handle | event: CallerArchived | OptOutListCommand[] | コマンド | event は購読対象 | 当該 Caller の Active な OptOutList 各々に `ArchiveList` コマンドを返す | 配下 OptOutList を search で列挙し、それぞれに ArchiveList を発行 |

> 注: 1 Caller あたり最大 6 集約 (Channel 数) のため chunked batch は不要。詳細は `subscribers/opt-out-list-archive.md` を参照。

## MessageCascadeCanceller

集約間整合性のための内部 Subscriber。MessageDispatch がキャンセルされたとき、配下の Message を連動キャンセルする。

| 項目 | 内容 |
| - | - |
| 種別 | 内部 (集約間整合性) |
| 購読イベント | `MessageDispatchCancelled` |
| 副作用 | 当該 Dispatch 配下の Message を `MessageReadRepository.search` で取得し、非終端の Message 各々に `Cancel` コマンドを発行 |
| 検索条件 | `MessageReadRepository.search(Criteria { dispatch: <該当 Dispatch>, status: 非終端の全 status })` |
| 失敗時挙動 | リトライ、永続失敗で DLQ。eventual consistency 前提 |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | event が `MessageDispatchCancelled` のとき true |
| handle | event: MessageDispatchCancelled | MessageCommand[] | コマンド | event は購読対象 | 配下 Message ごとに `Cancel` コマンドを返す | 配下 Message を search で列挙し、それぞれに Cancel コマンドを発行 |

> 注: search 結果が大規模な場合 (10k+ Message)、ハンドラはバッチ処理 (chunked) で発行する。実装の詳細は Infrastructure 層が担う。

## AuditLogger

全ドメインイベントを監査ログに永続化する Subscriber。GDPR・コンプライアンス対応として、
配信履歴・誰が何を行ったかを追跡可能にする。

| 項目 | 内容 |
| - | - |
| 種別 | 監査・コンプライアンス |
| 購読イベント | 全 DomainEvent (Message / MessageDispatch / Template の全 variant) |
| 副作用 | 監査ログストアへの append-only 書き込み (PII マスキング後) |
| マスキング | Address (Email/Phone) は `Address.masked()` を適用、Content の本文は集計のみ・本文は保存しない、トークン類は完全マスク |
| 保持期間 | コンプライアンスポリシーに従う (Caller 別の設定対応は将来) |
| 失敗時挙動 | リトライ。永続失敗時は即時アラート (監査ログ欠損は許容しない、重要度: 高) |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | - | - | 常に true (全イベント購読) |
| handle | event: DomainEvent | AuditLogEntry[] | コマンド | - | マスキング済みの AuditLogEntry を返す | 監査ログへの書き込み指示を返す |

> 注: AuditLogEntry は監査ログレコードの値オブジェクト。実装は Infrastructure 層 (例: BigQuery、Cloud Logging)。

# 共通の振る舞い

すべての Subscriber は以下の共通インターフェースを満たす:

| メソッド名 | 引数 | 戻り値 | 区分 | 説明 |
| - | - | - | - | - |
| handles | event: DomainEvent | 真偽値 | クエリ | このイベントを処理する対象か |
| handle | event: DomainEvent | DomainCommand[] または ExternalRequest[] | コマンド | 副作用 (他集約コマンド or 外部 I/O 指示) を返す |

`handle` の戻り値は副作用を起こす値オブジェクトのリストで、Subscriber 自身は副作用を起こさない (純粋関数として表現可能)。
実際の副作用は Application/Infrastructure 層が戻り値を受けて実行する (Hexagonal Architecture)。

# 購読関係マトリクス

| Event ↓ \\ Subscriber → | MessageEnqueuer | MessageRetrier | DispatchCounterUpdater | CallerWebhookNotifier | SuppressionListUpdater | SuppressionListArchiver | OptOutListArchiver | MessageCascadeCanceller | AuditLogger |
| - | - | - | - | - | - | - | - | - | - |
| MessageInitialized | ✓ | | | | | | | | ✓ |
| MessageRejected | | | ✓ | | | | | | ✓ |
| MessageSuppressed | | | ✓ | | | | | | ✓ |
| MessageOptedOut | | | ✓ | | | | | | ✓ |
| MessageThrottled | | | | | | | | | ✓ |
| MessageScheduled | | | ✓ | | | | | | ✓ |
| MessageRetryScheduled | ✓ | | | | | | | | ✓ |
| MessageEnqueued | | | | | | | | | ✓ |
| MessageDispatchingStarted | | | | | | | | | ✓ |
| MessageAttemptRecorded | | ✓ (nextStatus = TransientlyFailed) | ✓ (nextStatus = Sent/Failed/Exhausted) | ✓ (nextStatus = Failed/Exhausted) | | | | | ✓ |
| MessageDelivered | | | ✓ | ✓ | | | | | ✓ |
| MessageRead | | | | ✓ | | | | | ✓ |
| MessageClicked | | | | ✓ | | | | | ✓ |
| MessageBounced | | | ✓ | ✓ | ✓ (HardBounce 判定) | | | | ✓ |
| MessageCancelled | | | ✓ | | | | | | ✓ |
| MessageDispatchReceived | | | | | | | | | ✓ |
| MessageDispatchValidationStarted | | | | | | | | | ✓ |
| MessageDispatchRejected | | | | ✓ | | | | | ✓ |
| MessageDispatchExpansionStarted | | | | | | | | | ✓ |
| MessageDispatchExpanded | | | | ✓ | | | | | ✓ |
| MessageDispatchCancelled | | | | ✓ | | | | ✓ | ✓ |
| MessageDispatchCounterUpdated | | | | | | | | | ✓ |
| MessageDispatchCompleted | | | | ✓ | | | | | ✓ |
| TemplateCreated | | | | | | | | | ✓ |
| TemplateActivated | | | | | | | | | ✓ |
| TemplateArchived | | | | | | | | | ✓ |
| TemplateRevertedToDraft | | | | | | | | | ✓ |
| TemplateVariableAdded | | | | | | | | | ✓ |
| TemplateVariableRemoved | | | | | | | | | ✓ |
| TemplateVariableUpdated | | | | | | | | | ✓ |
| CallerRegistered | | | | | | | | | ✓ |
| CallerSuspended | | | | | | | | | ✓ |
| CallerResumed | | | | | | | | | ✓ |
| CallerRevoked | | | | | | | | | ✓ |
| CallerArchived | | | | | | ✓ | ✓ | | ✓ |
| CallerPiiPurged | | | | | | | | | ✓ |
| CallerWebhookConfigured | | | | | | | | | ✓ |
| CallerWebhookCleared | | | | | | | | | ✓ |
| CallerWebhookSecretRotated | | | | | | | | | ✓ |
| SuppressionListInitialized | | | | | | | | | ✓ |
| SuppressionEntryAdded | | | | | | | | | ✓ |
| SuppressionListArchived | | | | | | | | | ✓ |
| SuppressionEntryPurged | | | | | | | | | ✓ |
| OptOutListInitialized | | | | | | | | | ✓ |
| OptOutEntryAdded | | | | | | | | | ✓ |
| OptOutListArchived | | | | | | | | | ✓ |
| OptOutEntryPurged | | | | | | | | | ✓ |
