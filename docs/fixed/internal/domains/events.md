# コンテキスト

- ドメインイベント

本ドキュメントは crier の各集約 (Caller / Message / MessageDispatch / Template) が発行するドメインイベントを定義する。
イベントはドメインで起きた「過去の事実」の不変な記録であり、集約は Decider パターンの `decide` 関数を通じてイベントを発行する。

# 値オブジェクト

## イベント識別子 (EventIdentifier)

ドメインイベントを一意に識別する値。重複処理の検出に用いる。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | ULID | 1 | |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | EventIdentifier | ファクトリ | - | - | 新規 ULID で生成 (失敗しない) |
| from | value: 文字列 | EventIdentifier | ファクトリ | - | - | ULID 形式検証付き。違反時は ValidationError を返す |
| equals | other: EventIdentifier | 真偽値 | クエリ | - | - | 値の同一性 |

## ドメインイベント (DomainEvent)

すべてのイベント variant が共通して持つ抽象基底。Pure Event Sourcing において、集約状態は events のシーケンスを `evolve` で fold した結果として復元される。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 1 | イベント自身の一意識別 |
| aggregateIdentifier | 集約識別子 | (集約ごとに異なる) | 1 | どの集約で起きたか (Caller なら CallerIdentifier、Message なら MessageIdentifier、MessageDispatch なら MessageDispatchIdentifier、Template なら TemplateIdentifier、SuppressionList なら SuppressionListIdentifier、OptOutList なら OptOutListIdentifier) |
| occurredAt | 発生時刻 | Instant | 1 | UTC で保持 |
| eventVersion | イベントバージョン | 整数 | 1 | 1 以上。スキーマ進化用、初期値は 1 |

### 不変条件

- すべての DomainEvent は immutable (生成後フィールドは変更不可)
- `eventIdentifier` は全 DomainEvent にわたって一意

### 振る舞い (各 variant に共通)

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: DomainEvent | 真偽値 | クエリ | - | - | `eventIdentifier` の同一性 |
| isOlderThan | other: DomainEvent | 真偽値 | クエリ | - | - | `occurredAt` が other より前か |

## 呼び出し元イベント (CallerEvent)

Caller 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `CallerIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| CallerRegistered | serviceAccountEmail: ServiceAccountEmail, webhook: CallerWebhook | 新規登録 (state → Active) |
| CallerSuspended | reason: 文字列? | 一時停止 (state → Suspended)。reason 指定時は 1〜500 文字 |
| CallerResumed | - | 停止解除 (state → Active) |
| CallerRevoked | - | システム側の永久取消 (state → Revoked) |
| CallerArchived | source: ArchiveSource | アカウント閉鎖 (state → Archived)。本人意思 / オペレータ / システム自動の 3 経路を `source` で識別 (ADR-006) |
| CallerPiiPurged | purgeReason: PurgeReason | Caller の PII (`serviceAccountEmail` / `webhook`) を論理削除する Tombstone (state は変更されず Archived 状態を維持)。`evolve` で `serviceAccountEmail` を `<purged>` マーカーに、`webhook` を `Disabled` に reduce する (ADR-008) |
| CallerWebhookConfigured | configuration: WebhookConfiguration | Webhook 設定追加・更新 |
| CallerWebhookCleared | - | Webhook 設定解除 |
| CallerWebhookSecretRotated | newSecret: WebhookSigningSecret | secret rotate |

> 注: `WebhookSigningSecret` は audit log 上では `WebhookSigningSecret.masked()` (`***`) で記録される (`subscribers/audit-log-record.md` 参照)。EventStore 上は暗号化または KMS 管理が必要 (実装詳細、本ドキュメント範囲外)。

## メッセージイベント (MessageEvent)

Message 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `MessageIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| MessageInitialized | message: Message | Dispatch 展開時に Message が生成された。`message` は単一 Message 集約 (identifier / dispatch / channel / sender / address / content / template? / retryPolicy / timeline) を保持 |
| MessageRejected | reason: RejectionReason | 検証失敗で拒否された (state → Rejected) |
| MessageSuppressed | - | SuppressionList ヒット (state → Suppressed) |
| MessageOptedOut | - | 購読停止検出 (state → OptedOut) |
| MessageThrottled | - | レート制限 / QuietHours で抑制 (state → Throttled) |
| MessageScheduled | scheduledAt: Instant | 予約配信時刻待ちへ (state → Scheduled) |
| MessageRetryScheduled | nextRetryAt: Instant | リトライ予約 (state → RetryScheduled) |
| MessageEnqueued | - | キュー投入完了 (state → Queued) |
| MessageDispatchingStarted | - | プロバイダー API 呼び出し開始 (state → Dispatching) |
| MessageAttemptRecorded | attempt: DeliveryAttempt, nextStatus: DeliveryStatus | 配送試行を記録。`nextStatus` は `MessageState.afterAttempt` で算出された次状態 |
| MessageDelivered | at: Instant | エンドポイント到達確認 (state → Delivered) |
| MessageRead | at: Instant | 既読確認 (state → Read) |
| MessageClicked | at: Instant | リンククリック確認 (state → Clicked) |
| MessageBounced | at: Instant | 配送不能 (state → Bounced) |
| MessageCancelled | - | 個別または Dispatch 連鎖キャンセル (state → Cancelled) |

> 注: `MessageAttemptRecorded.nextStatus` には `Sent` / `TransientlyFailed` / `Failed` / `Exhausted` のいずれかが含まれる。

## メッセージ送信イベント (MessageDispatchEvent)

MessageDispatch 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `MessageDispatchIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| MessageDispatchReceived | requestIdentity: RequestIdentity, priority: DispatchPriority, payload: DispatchPayload, intendedAddresses: Address (1..N), schedule: Schedule (0..1) | API で送信指示を受領 (state → Received)。`priority` は Outbox publisher による topic ルーティングに用いる |
| MessageDispatchValidationStarted | - | 検証開始 (state → Validating) |
| MessageDispatchRejected | reason: RejectionReason | 検証失敗 (state → Rejected) |
| MessageDispatchExpansionStarted | - | Message 展開開始 (state → Expanding) |
| MessageDispatchExpanded | expandedCount: 整数 | 展開完了 (state → Expanded)。`expandedCount` は `intendedAddresses` の件数に一致 (1 以上)。Message 全件生成方針のため部分展開は発生しない |
| MessageDispatchCancelled | reason: CancellationReason | 全体キャンセル (state → Cancelled、cancellation 設定) |
| MessageDispatchCounterUpdated | newCounters: ExpandedCounters | 個別 Message の状態変化を反映した counters 更新 |
| MessageDispatchCompleted | - | 全 Message が終端状態に到達 (state → Completed) |

## テンプレートイベント (TemplateEvent)

Template 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `TemplateIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| TemplateCreated | owner: CallerIdentifier, name: TemplateName, content: Content, variables: TemplateVariable (0..N) | テンプレートが新規作成 (state → Draft、Caller スコープで所有) |
| TemplateActivated | - | 公開 (state → Active) |
| TemplateArchived | - | アーカイブ (state → Archived) |
| TemplateRevertedToDraft | - | 編集状態へ戻す (state → Draft) |
| TemplateVariableAdded | variable: TemplateVariable | 変数宣言を追加 |
| TemplateVariableRemoved | name: 文字列 | 変数宣言を削除 |
| TemplateVariableUpdated | variable: TemplateVariable | 変数宣言を更新 |

## サプレッションリストイベント (SuppressionListEvent)

SuppressionList 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `SuppressionListIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| SuppressionListInitialized | caller: CallerIdentifier, channel: Channel | 集約の新規生成 (state → Active)。初回 `AddSuppressionEntry` コマンドの結果として `SuppressionEntryAdded` と同時発行 |
| SuppressionEntryAdded | address: Address, reason: SuppressionReason, source: SuppressionSource | 受信者宛先 1 件をサプレッションリストに登録。`occurredAt` は `DomainEvent.occurredAt` を用いる |
| SuppressionListArchived | - | 集約のアーカイブ (state → Archived)。Caller アーカイブ連鎖時に発行 |
| SuppressionEntryPurged | addressDigest: 文字列, purgeReason: PurgeReason | 1 件の SuppressionEntry を論理削除する Tombstone。`addressDigest` は元 address の SHA-256 ハッシュ (元 address は復元不可)。`evolve` で entries から該当 entry を filter する (ADR-008) |

> 注: `SuppressionEntryAdded` の payload に `occurredAt` を別途持たせず `DomainEvent.occurredAt` で代用する。SuppressionEntry 値オブジェクト復元時には DomainEvent から `occurredAt` を引き当てる。

## オプトアウトリストイベント (OptOutListEvent)

OptOutList 集約が発行するドメインイベントを表す。
`aggregateIdentifier` の型は `OptOutListIdentifier` で固定。

以下のいずれかを取る:

| variant | 追加ペイロード | 意味 |
| - | - | - |
| OptOutListInitialized | caller: CallerIdentifier, channel: Channel | 集約の新規生成 (state → Active)。初回 `AddOptOutEntry` コマンドの結果として `OptOutEntryAdded` と同時発行 |
| OptOutEntryAdded | address: Address, source: OptOutSource | 受信者宛先 1 件をオプトアウトリストに登録。`occurredAt` は `DomainEvent.occurredAt` を用いる |
| OptOutListArchived | - | 集約のアーカイブ (state → Archived)。Caller アーカイブ連鎖時に発行 |
| OptOutEntryPurged | addressDigest: 文字列, purgeReason: PurgeReason | 1 件の OptOutEntry を論理削除する Tombstone。`addressDigest` は元 address の SHA-256 ハッシュ (元 address は復元不可)。`evolve` で entries から該当 entry を filter する (ADR-008) |

> 注: `OptOutEntryAdded` の payload に `occurredAt` を別途持たせず `DomainEvent.occurredAt` で代用する。OptOutEntry 値オブジェクト復元時には DomainEvent から `occurredAt` を引き当てる。

---

## 購読 (Subscriber) との関係

各 DomainEvent は、`subscribers.md` で定義される Domain Service が購読する。
購読関係 (どの Subscriber がどの Event を受け取るか) は `subscribers.md` を参照。

## 永続化方針

crier は **Pure Event Sourcing** を採用する:

- 集約の状態は永続化せず、events を append-only に記録する
- 状態は events のシーケンスを `initialState` から `evolve` で fold して再構築する
- `eventIdentifier` の一意性により、重複適用を検出できる
- snapshot は実装最適化として後付け可能
