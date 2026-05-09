# CallerWebhookNotifier

## 概要

ドメインイベントを Caller アプリケーションが登録した Webhook URL に署名付き HTTP POST で通知する外部通知 Subscriber。
配信状態 (送信完了 / 失敗 / バウンス / 既読 / クリック / Dispatch 完了 / Dispatch キャンセル等) を Caller がポーリングなしで把握できるようにする。

## 種別

外部通知

## 購読イベント

| イベント | フィルタ条件 | 備考 |
| - | - | - |
| MessageDelivered | なし | 個別 Message の到達確認 |
| MessageRead | なし | 既読確認 (Push / LINE / Email open) |
| MessageClicked | なし | リンククリック確認 |
| MessageBounced | なし | 配送不能 |
| MessageAttemptRecorded | `nextStatus IN (Failed, Exhausted)` | 永続失敗 / リトライ上限到達 |
| MessageDispatchExpanded | なし | Dispatch の Message 展開完了 |
| MessageDispatchRejected | なし | Dispatch 検証失敗 |
| MessageDispatchCompleted | なし | Dispatch の全 Message 終端到達 |
| MessageDispatchCancelled | なし | Dispatch 全体キャンセル |

## 入力 (Event Payload)

| フィールド名 | 論理名 | 型 | 備考 |
| - | - | - | - |
| eventIdentifier | イベント識別子 | EventIdentifier | 冪等性キーとして payload に含める |
| aggregateIdentifier | 集約識別子 | MessageIdentifier または MessageDispatchIdentifier | event 種別による |
| occurredAt | 発生時刻 | 日時 | |
| (variant 固有 payload) | | | event 種別ごとの追加フィールド |

## 副作用

- 当該 Caller の `webhookConfiguration.url` に HTTP POST リクエストを送信する。
- リクエストボディは event の正規化 JSON 表現 + Caller 用メタデータ (eventIdentifier, occurredAt, aggregateIdentifier, eventType) で構成する。
- ヘッダに `X-Crier-Signature` (`webhookConfiguration.sign(body)` の戻り値) を付与し、Caller 側で受信検証可能にする。

### リクエスト形式

| 要素 | 値 |
| - | - |
| Method | POST |
| URL | Caller 集約の `webhookConfiguration.url` |
| Header `Content-Type` | `application/json` |
| Header `X-Crier-Event-Type` | event variant 名 (例: `MessageDelivered`) |
| Header `X-Crier-Event-Id` | `eventIdentifier` (Caller 側冪等性キー) |
| Header `X-Crier-Signature` | `webhookConfiguration.sign(body)` (内部的に `HMAC-SHA256(signingSecret, body).hex()`) |
| Body | event の JSON 表現 + メタデータ |

## 主シナリオ

### シーケンス図

```mermaid
sequenceDiagram
    participant Sub as CallerWebhookNotifier
    participant CallerRepo as CallerReadRepository
    participant Resolver as DispatchResolver
    participant HTTP as HttpClient
    participant Caller as Caller Webhook Endpoint

    Sub->>Sub: handle(event) → CallerIdentifier 算出
    Sub->>CallerRepo: find(callerIdentifier)
    CallerRepo-->>Sub: Caller (webhookConfiguration は 0..1)
    Note over Sub,CallerRepo: Caller.webhookConfiguration == null → スキップ

    Sub->>Sub: payload を JSON 化 + webhookConfiguration.sign(body)
    Sub->>HTTP: POST webhookConfiguration.url with signed body
    HTTP->>Caller: HTTP POST
    Caller-->>HTTP: 2xx (成功)
    HTTP-->>Sub: 成功
    Note over Sub: 失敗時はリトライポリシー適用
```

### 詳細ステップ

1. Pub/Sub message を受信
2. `handle(event)` で対象 `CallerIdentifier` を算出
   - Message 系 event の場合: `MessageEventStore.load(event.aggregateIdentifier)` で Message state を復元 → `MessageDispatchEventStore.load(state.dispatch)` で Dispatch state を復元 → `dispatchState.requestIdentity.caller` を取得
   - MessageDispatch 系 event の場合: `MessageDispatchEventStore.load(event.aggregateIdentifier)` で Dispatch state を復元 → `dispatchState.requestIdentity.caller` を取得
3. `CallerReadRepository.find(callerIdentifier)` で Caller を取得
   - 取得失敗 → 代替: **Caller 不存在**
4. `Caller.webhookConfiguration` を確認
   - null → 代替: **webhook 未設定 (スキップ)**
5. ペイロードを JSON 化:
   - `{ eventType: "<variant 名>", eventIdentifier, occurredAt, aggregateIdentifier, ...variant 固有 payload }`
6. `signature = caller.webhookConfiguration.sign(body)` を計算 (内部的に HMAC-SHA256 を constant-time で計算)
7. `HttpClient.post(caller.webhookConfiguration.url, headers, body)` で送信
   - 2xx 応答 → ack して終了
   - 4xx 応答 (一部) → 代替: **永続失敗 (Caller 設定不正)**
   - 5xx / タイムアウト / ネットワークエラー → 代替: **一過性失敗 (リトライ)**

## 代替シナリオ

### Caller 不存在

- **発生条件**: ステップ 3 で `CallerReadRepository.find` が None を返した場合
- **動作**: 警告ログを記録し ack して終了 (Caller が削除済みのケースを許容)
- **結果**: HTTP 呼び出しなし

### webhook 未設定 (スキップ)

- **発生条件**: ステップ 4 で `Caller.webhookConfiguration` が null
- **動作**: ack して終了 (Webhook 通知を希望しない Caller を許容)
- **結果**: HTTP 呼び出しなし

### 一過性失敗 (リトライ)

- **発生条件**: ステップ 7 で 5xx / タイムアウト / ネットワークエラーが発生
- **動作**: nack して Pub/Sub の retry に委ねる
- **リトライポリシー**: 指数バックオフ (initialDelay = 30s, maxDelay = 1h, maxAttempts = 8)
- **結果**: 試行上限内なら後続 retry で再送、超過時は DLQ

### 永続失敗 (Caller 設定不正)

- **発生条件**: ステップ 7 で 4xx 応答 (404 Not Found / 410 Gone / 401 Unauthorized 等)
- **動作**: ack して終了 + DLQ 用の audit log を記録 + Caller オペレータ通知
- **結果**: HTTP 呼び出しは中止、Caller が webhookURL を修正するまで該当 event は通知されない

> 注: 4xx 応答のうち 408 Request Timeout / 425 Too Early / 429 Too Many Requests はリトライ対象とする (ProviderName のように責務に応じて分類する詳細は別 ADR で決定)。

## 冪等性

- Caller 側に冪等性を担保する責任の一部を委譲する: HTTP ヘッダ `X-Crier-Event-Id` を Caller 側で重複検出キーとして利用してもらう。
- 本 Subscriber 自身は Pub/Sub の at-least-once delivery を前提に重複送信を許容する (HTTP リクエストは冪等にできないため)。
- 同一 event の重複配送に対する HTTP リクエストの重複は、Caller 側で `X-Crier-Event-Id` でデドュープすることで吸収する。

## 失敗時挙動

| 失敗種別 | 対応 |
| - | - |
| HTTP 5xx / タイムアウト / ネットワークエラー | 指数バックオフでリトライ |
| HTTP 4xx の一過性 (408 / 425 / 429) | 指数バックオフでリトライ |
| HTTP 4xx の永続 (401 / 404 / 410 等) | ack + DLQ 退避 + Caller 通知 |
| Caller 不存在 | 警告ログ + ack |
| webhookConfiguration 未設定 | ack |
| 永続失敗 (DLQ) | オペレータ通知 (重要度: 低、Caller の設定責任) |

## 関連集約 / Repository / Port

| 種別 | 名前 | メソッド | 用途 |
| - | - | - | - |
| ReadRepository | `CallerReadRepository` | `find` | `webhookConfiguration` (URL + 署名 secret) 取得 |
| EventStore | `MessageEventStore` | `load` | Message → Dispatch → Caller の解決 |
| EventStore | `MessageDispatchEventStore` | `load` | Dispatch → Caller の解決 |
| HttpClient | (port) | `post` | 外部 Webhook URL への HTTP 送信 |

## 発行ドメインイベント

なし (本 Subscriber は外部 I/O のみで、ドメインイベントは発行しない)。

## 備考

- Caller 集約には `webhookConfiguration: WebhookConfiguration?` (URL と signingSecret の組) フィールドを持つ。詳細は `caller.md` 参照。
- HMAC 署名アルゴリズム (SHA-256 固定 / バージョニング) の詳細は別 ADR で確定する。`WebhookConfiguration.sign` の実装は constant-time な HMAC-SHA256 を採用する。
- 大規模配信時に Caller 側のレート制限を超過する場合に備え、Caller ごとの送信レート制御 (token bucket 等) を将来拡張として検討する。
- DLQ から手動再送する運用ツールは別途開発が必要。
