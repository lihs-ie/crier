# 内部 ACL (Anti-Corruption Layer)

# コンテキスト

- 本 BC が他 BC events を購読し、本 BC モデルへ翻訳するルールを定義する
- ADR-010 §10-4 に従い、本 BC は他 BC の `crier-{他BC}-events` のみを import 可能。他 BC の `crier-{他BC}-domain` への直接依存は禁止
- 翻訳責務は `crier-dispatch-acl` パッケージで実装される

「ACL」という語は本ドキュメント内では **内部 ACL** (BC ↔ BC 境界) を指す。外部プロバイダ payload 翻訳 (外部 ACL) は WebhookIngestion BC の責務であり、本 BC では扱わない。

# 受信対象 BC events

本 BC は以下の他 BC events を購読する。

| 送信側 BC | 受信 events | 受信目的 |
|---|---|---|
| Delivery BC | MessageEvent の状態遷移系 (詳細は本ファイル §Delivery BC events 翻訳) | `MessageDispatch.RecordMessageOutcome` コマンドの引数 `newStatus` を導出し、counters を更新 |
| CallerManagement BC | CallerEvent (Caller 状態 / Webhook 設定変更系) | `caller-snapshot.md` の Read Model を更新 |
| TemplateManagement BC | TemplateEvent (Template 状態 / variables 変更系) | `template-snapshot.md` の Read Model を更新 |

本ファイルでは Delivery BC events の翻訳ルールを中心に記述する。CallerManagement / TemplateManagement BC events からの snapshot 射影規則の概要は `caller-snapshot.md` / `template-snapshot.md` の §元 events からの射影規則を参照する。

# Delivery BC events 翻訳 (dispatch-counter-update-subscriber)

## 責務

本 BC 内 Subscriber である `dispatch-counter-update-subscriber` (ADR-009 §9-7) は Delivery BC の Message 状態遷移イベントを購読し、対応する MessageDispatch 集約の `counters` を更新する。

集約間整合性 (Message → MessageDispatch) を eventual consistency で実現する。

詳細仕様は `../../subscribers/dispatch-counter-update.md` を参照。本ファイルでは Delivery BC events ↔ Dispatch BC コマンドの翻訳マッピングのみを定義する。

## 受信対象 events (Delivery BC)

Delivery BC の `crier-delivery-events` から以下を購読する。

| Delivery BC event | フィルタ条件 | 翻訳対象 |
|---|---|---|
| MessageSent | なし | (現状本 BC では未購読。Delivery BC が `MessageAttemptRecorded(nextStatus=Sent)` で代替するため、本 BC は MessageAttemptRecorded のみ受信) |
| MessageDelivered | なし | DeliveryStatus = Delivered (succeeded カテゴリ) |
| MessageBounced | なし | DeliveryStatus = Bounced (failed カテゴリ) |
| MessageRead | なし | (本 BC では counters 更新対象外。DeliveryStatus は Read だが、`succeeded` カテゴリ内の細分化のため counters の総数は変動しない。詳細は `../../subscribers/dispatch-counter-update.md` の購読 events 表を参照し、現状未購読) |
| MessageClicked | なし | (同上、現状未購読) |
| MessageRejected | なし | DeliveryStatus = Rejected (filtered カテゴリ) |
| MessageSuppressed | なし | DeliveryStatus = Suppressed (filtered カテゴリ) |
| MessageOptedOut | なし | DeliveryStatus = OptedOut (filtered カテゴリ) |
| MessageThrottled | なし | (現状未購読。MessageEnqueued 後の MessageDispatchingStarted で flow が継続するため、counters への直接影響はない) |
| MessageScheduled | なし | DeliveryStatus = Scheduled (inFlight 内訳変化、failed/succeeded/filtered には加算しない) |
| MessageCancelled | なし | DeliveryStatus = Cancelled (filtered カテゴリ) |
| MessageAttemptRecorded | nextStatus IN (Sent, Failed, Exhausted) | DeliveryStatus = nextStatus の値 (Sent → succeeded、Failed / Exhausted → failed) |
| MessageFailed | なし | (`MessageAttemptRecorded(nextStatus=Failed)` で代替されるため、Delivery BC からの単独 event 発行はない想定。Delivery BC events 仕様の最終確定で位置付けが変わる場合は本表を更新) |
| MessageExhausted | なし | (同上、`MessageAttemptRecorded(nextStatus=Exhausted)` で代替) |

> 注: 上記表は本 BC が翻訳対象とする events のみを列挙する。Delivery BC events のフル仕様は Delivery BC `events.md` (執筆予定) を一次ソースとする。

## 翻訳ルール (event → command)

受信した Delivery BC event から本 BC の `MessageDispatch.RecordMessageOutcome` コマンドの引数 `newStatus: DeliveryStatus` を導出する規則。

| 受信 event (Delivery BC) | 翻訳後 command 引数 newStatus | 備考 |
|---|---|---|
| MessageRejected | DeliveryStatus.Rejected | filtered カテゴリ加算 |
| MessageSuppressed | DeliveryStatus.Suppressed | filtered カテゴリ加算 |
| MessageOptedOut | DeliveryStatus.OptedOut | filtered カテゴリ加算 |
| MessageScheduled | DeliveryStatus.Scheduled | inFlight 内訳変化のみ (succeeded / failed / filtered には影響なし) |
| MessageDelivered | DeliveryStatus.Delivered | succeeded カテゴリ加算 |
| MessageBounced | DeliveryStatus.Bounced | failed カテゴリ加算 |
| MessageCancelled | DeliveryStatus.Cancelled | filtered カテゴリ加算 |
| MessageAttemptRecorded | event.payload.nextStatus (Sent / Failed / Exhausted) | Sent → succeeded / Failed / Exhausted → failed |

> `DeliveryStatus` は Delivery BC が一次ソースとして所有する型である。本 BC は Shared Kernel ではなく ACL 経由でこの型と等価な内部表現を保持する (例: `DispatchOutcomeStatus` のような本 BC 独自 enum を ACL で定義し、`MessageDispatch.RecordMessageOutcome` の引数として用いる)。本 BC 独自 enum の variant 集合は上記マッピングと 1:1 に対応する。

## 翻訳ステップ

1. Pub/Sub `domain-events` topic から Delivery BC event を受信
2. `dispatch-counter-update-subscriber` の handler で event の variant を判定し、上記表に従い `newStatus` を導出
3. event payload からは `messageIdentifier` (= event.aggregateIdentifier) のみが分かるため、対応する `dispatchIdentifier` を取得する必要がある:
   - `MessageEventStore.load(messageIdentifier)` を呼び、Delivery BC の Message events を取得 (本 BC は ADR-010 §10-5 の依存方向ルール上 Delivery BC の `crier-delivery-domain` には依存できないが、`MessageEventStore` の port 経由で events 列を取得し、本 BC ACL 内で「Message events から `dispatch` フィールドを抽出する」最小限の射影を行う)
   - 詳細は `../../subscribers/dispatch-counter-update.md` のシーケンス図参照
4. `MessageDispatchEventStore.load(dispatchIdentifier)` で本 BC の MessageDispatch events を取得
5. `evolve` で MessageDispatch state を復元
6. `dispatchState.status` が終端 (Rejected / Cancelled / Completed) なら何もせず ack して終了 (重複処理 / 状態不整合)
7. 終端でなければ `MessageDispatch.decide(RecordMessageOutcome(newStatus), dispatchState)` を呼ぶ
8. 戻り値の events を `MessageDispatchEventStore.appends` で永続化、`EventBus.publishes` で発行

## 失敗時挙動

`../../subscribers/dispatch-counter-update.md` §失敗時挙動 を踏襲する。要点のみ:

| 失敗種別 | 対応 |
|---|---|
| Firestore append エラー (一時的) | Pub/Sub の自動 retry に委ねる (ackDeadline 内に nack) |
| expectedVersion mismatch | nack して retry。最新 events を再 load して再評価 |
| Firestore append エラー (永続的) | 最大試行回数超過で DLQ へ退避 |
| 永続失敗 (DLQ 退避) | オペレータ通知 (重要度: 中、集約間整合性が破綻するため) |

## 冪等性

- `eventIdentifier` を冪等性キーとする。同一 event を複数回受信しても counter 更新は 1 回のみ反映される
- 実装上、MessageDispatch の `counters` は monotonic に進む構造ではないため、`expectedVersion` の楽観的同時実行制御で重複適用を防ぐ
- 同一 event が異なるインスタンスに重複配送された場合、最初の append が成功し、後続は expectedVersion mismatch で reject される (Pub/Sub retry で再評価)

# CallerManagement BC events 翻訳 (snapshot 更新)

`caller-snapshot.md` §元 events からの射影規則 を参照。本 ACL は CallerManagement BC の以下 events から `CallerSnapshot` Read Model を更新する。

| 受信 event (CallerManagement BC) | snapshot 更新 |
|---|---|
| CallerRegistered | snapshot 新規生成 (isActive = true) |
| CallerSuspended / CallerRevoked / CallerArchived | isActive = false に更新 |
| CallerResumed | isActive = true に更新 |
| CallerWebhookConfigured / CallerWebhookSecretRotated | webhookSigningSecretDigest を SHA-256 で算出して更新 |
| CallerWebhookCleared | webhookSigningSecretDigest を未設定に更新 |
| CallerPiiPurged | webhookSigningSecretDigest を未設定に更新 (PII Tombstone) |

ハッシュ計算規則 (SHA-256、salt なし、16 進小文字エンコーディング) は本 ACL で固定する。

# TemplateManagement BC events 翻訳 (snapshot 更新)

`template-snapshot.md` §元 events からの射影規則 を参照。本 ACL は TemplateManagement BC の以下 events から `TemplateSnapshot` Read Model を更新する。

| 受信 event (TemplateManagement BC) | snapshot 更新 |
|---|---|
| TemplateInitialized | snapshot 新規生成 (isActive = false、channel と初期 variables を設定) |
| TemplateActivated | isActive = true に更新 |
| TemplateArchived / TemplateRevertedToDraft | isActive = false に更新 |
| TemplateVariableAdded / TemplateVariableRemoved / TemplateVariableUpdated | variables を該当 name で更新 |

> 本 BC は Template の `body` (I18nMap) を保持しないため、`body` 関連の events は射影対象外 (将来的に Template events 仕様で body 変更 event が追加された場合も本 BC では無視する)。

# 依存方向と実装責務

ADR-010 §10-5 の依存方向ルール:

```
crier-dispatch-acl は以下に依存可能:
  - crier-kernel (Shared Kernel)
  - crier-dispatch-domain (自 BC)
  - crier-delivery-events (他 BC events のみ)
  - crier-caller-management-events (他 BC events のみ)
  - crier-template-management-events (他 BC events のみ)

crier-dispatch-acl は以下に依存禁止:
  - 他 BC の domain / acl / infra 全 package
```

本 ACL の実装責務:

- 他 BC events の受信 schema を本 BC 内モデル (Snapshot / DeliveryStatus 等価 enum) へ翻訳
- 翻訳失敗時のエラーは本 BC 独自のエラー値 (例: `AclTranslationError`) として返却
- 送信側 BC が events スキーマを変更した際の互換性破壊を本 ACL のテストで検出 (CI で実行)

# 関連

- ADR-010 §10-4: Published Language + 受信 BC ACL
- ADR-010 §10-5: 依存方向ルール
- ADR-012 §12-2: CallerManagement BC events 翻訳節の `CallerRegistered` (旧 `CallerInitialized` を rename) は ADR-012 §12-2 で論理モデル準拠に統一済み
- 本 BC 内 Subscriber: `../../subscribers/dispatch-counter-update.md` (Delivery BC events 翻訳の主要利用元)
- snapshot 設計: `caller-snapshot.md` / `template-snapshot.md`
- 関連 repositories: `repositories.md`
