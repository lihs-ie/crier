# Caller Snapshot (Dispatch BC 用)

# コンテキスト

- CallerManagement BC が所有する Caller 集約のうち、Dispatch BC が送信権限判定に必要とする最小情報の射影
- ADR-010 §10-2 に従い、本 BC は CallerManagement BC の `crier-caller-management-domain` を直接参照しない。`crier-caller-management-events` を `crier-dispatch-acl` で受信し、本 BC 内のモデルへ翻訳する
- 本 snapshot は権威集約ではない。状態の唯一の真実 (source of truth) は CallerManagement BC の Caller 集約であり、本 snapshot は Read Model として eventual consistency で更新される

# 用途

- 受領時の Caller 認可判定 (`message-dispatch` UC、`validate-dispatch` UC)
- 送信時に Caller への通知署名検証 (`WebhookSigningSecret` ハッシュとの照合は別 BC の責務だが、Dispatch BC が「正しい signing secret が登録されている Caller か」を判定する場合に備えてハッシュのみ保持)

論理モデル (`../../domains/caller.md`) のフル集約のうち、`serviceAccountEmail` / `webhook` の URL 値 / `suspension.reason` / `revocation` / `archival` 等は本 BC では保持しない。Caller がいかなる理由で Active を失っているかは Dispatch BC では区別する必要がなく、`isActive: 真偽値` だけで判定が成立する。

# 構造

## CallerSnapshot

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 呼び出し元識別子 | CallerIdentifier | 1 | Shared Kernel の `Identifier` 基底に従う |
| isActive | アクティブ判定 | 真偽値 | 1 | CallerManagement BC の `CallerState` が `Active` のときのみ true。Suspended / Revoked / Archived はすべて false |
| webhookSigningSecretDigest | Webhook 署名鍵ダイジェスト | 文字列 | 0..1 | `WebhookSigningSecret` の SHA-256 ハッシュ (16 進文字列)。Caller が Webhook 設定を持つ場合のみ存在。Dispatch BC は実体を保持しない |

## 不変条件

- `isActive = true` の Caller のみ送信指示の受領が許容される (`message-dispatch` UC ステップ 2、`validate-dispatch` UC ステップ 7)
- `webhookSigningSecretDigest` は元 `WebhookSigningSecret` を復元する用途には用いない (一方向ハッシュ)
- `webhookSigningSecretDigest` の存在は Caller が Webhook 設定を持つことを意味する。Dispatch BC は本 snapshot を直接 Webhook 通知発信には使わず、通知発信責務を持つ `caller-webhook-notify-subscriber` (CallerManagement BC) が独自に Caller 集約から最新値を引き当てる

## 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| canDispatch | - | 真偽値 | クエリ | - | - | `isActive = true` を返す。受領時の Caller 認可判定に用いる |
| equals | other: CallerSnapshot | 真偽値 | クエリ | - | - | identifier の同一性 |

# 元 events からの射影規則

CallerManagement BC が公開する `crier-caller-management-events` から本 snapshot を構築する射影は受信側 ACL (`acl.md`) で定義する。射影規則の概要:

| 元イベント (CallerManagement BC) | snapshot への効果 |
|---|---|
| CallerRegistered | snapshot 新規生成 (isActive = true、webhookSigningSecretDigest は webhook が同時に設定された場合のみ算出) |
| CallerSuspended | isActive = false に更新 |
| CallerResumed | isActive = true に更新 |
| CallerRevoked | isActive = false に更新 (以後 Active には戻らない) |
| CallerArchived | isActive = false に更新 |
| CallerWebhookConfigured | webhookSigningSecretDigest を payload の `WebhookSigningSecret` から SHA-256 で算出して更新 |
| CallerWebhookCleared | webhookSigningSecretDigest を未設定 (0..1 のうち未指定) に更新 |
| CallerWebhookSecretRotated | webhookSigningSecretDigest を payload の新 `WebhookSigningSecret` から再計算 |
| CallerPiiPurged | webhookSigningSecretDigest を未設定に更新 (PII Tombstone)。`isActive` は変更しない (元の `CallerArchived` で false 化済み) |

> ハッシュ計算の詳細 (salt の有無、エンコーディング) は `acl.md` で定義する。

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier の基底 | `Identifier` (`../_shared-kernel/identifier.md`) |

# 永続化

CallerSnapshot は Read Model として実装される。Read Model の物理仕様は `../../infrastructure/` 配下で別途定義する。

本 BC の Application Service は本 snapshot を以下のいずれかの経路で取得する。

- (推奨) Dispatch BC 内 Read Repository (例: 仮称 `CallerSnapshotReadRepository.find(CallerIdentifier)`) で取得。具体的な repository 仕様は `repositories.md` の「将来拡張」を参照
- (代替) CallerManagement BC の `CallerReadRepository.find` を直接呼ぶ。ただし ADR-010 §10-5 の依存方向 (`crier-dispatch-domain` から他 BC `infra` を参照しない) を維持するため、Application Service 層から CallerManagement BC の port を経由する形でのみ許容する

実装時の選択は ADR-010 §10-5 の依存方向ルールを満たす範囲で決定する。

# 関連

- 論理モデル (権威集約): `../../domains/caller.md`
- 元 events: `../caller-management/events.md` (CallerManagement BC が公開する Published Language)
- ACL 翻訳ルール: `acl.md` (本 BC の内部 ACL)
- ADR-010 §10-2: BC ごとモデル独立 (snapshot は本 BC が独自に保持する Caller の射影)
- ADR-010 §10-4: Published Language + 受信 BC ACL
