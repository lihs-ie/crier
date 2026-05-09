# CallerSnapshot

# コンテキスト

Delivery BC が CallerManagement BC から内部 ACL 経由で取得する Caller の参照モデル。
本 BC が Caller を必要とするのはチャネル別 dispatcher が外部プロバイダ呼び出し前に「発信側 Caller が現在も Active か」を確認する局面のみであり、Caller 集約の全責務 (`serviceAccountEmail` / `webhookConfiguration` / `suspension` / `revocation` / `archival` / PII 消去) を本 BC で再現する必要はない。

ADR-010 §10-4 に従い、本 BC は CallerManagement BC の Published Language (`crier-caller-management-events`) のみを import し、本 BC 内の `acl/` モジュールで snapshot 値オブジェクトへ翻訳する。CallerManagement BC の `caller-management/caller.md` (フル集約) は本 BC から直接参照しない。

> 本 BC の `caller-webhook-notify-subscriber` は CallerManagement BC のサービスであり、Webhook URL 経由の通知発信は CallerManagement BC の責務。Delivery BC はそれと独立に、dispatcher の発信判定 (送信を続行してよいか) のための最小情報のみを保持する。

# 値オブジェクト

## CallerSnapshot

CallerManagement BC events を本 BC で射影した最小 snapshot。

### フィールド

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| identifier | 識別子 | CallerIdentifier | 1 | CallerManagement BC の集約識別子 |
| isActive | 有効フラグ | 真偽値 | 1 | true: Caller が現在 Active 状態 / false: Suspended / Revoked / Archived のいずれか |
| timeline | タイムライン | Timeline | 1 | snapshot 自身の最終更新時刻 (events 反映時刻) |

### 不変条件

- `isActive` は CallerManagement BC events の射影で決まる。本 BC は events 受信時に値を上書きするのみで、本 BC 側で独自に変更しない
- 本 snapshot は Caller の `serviceAccountEmail` / `webhookConfiguration` / `webhookSigningSecret` / `suspension reason` / `archival source` / PII 状態を保持しない (Delivery BC の責務外)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| isActive | - | 真偽値 | クエリ | - | - | `isActive` フィールドを返す |

## CallerIdentifier

CallerManagement BC の集約識別子。本 BC では Message 集約の `dispatch` (MessageDispatchIdentifier) 経由で参照される MessageDispatch の所有者として、また snapshot のキーとして使用される。識別子の構造定義は CallerManagement BC を一次ソースとし、本 BC では Shared Kernel の Identifier 基底を介して再利用する (本 BC で独自構造を持たない)。

# 用途

| 用途 | 利用箇所 | 備考 |
| - | - | - |
| 発信側 Caller の有効性検証 | チャネル別 dispatcher (`email-dispatcher` / `sms-dispatcher` / `push-dispatcher` / `thirdparty-dispatcher`) | 外部プロバイダ呼び出し直前に `isActive = false` の場合は送信を中止し Message を `Cancel` で終端させる (Cancel コマンドの事前条件「非終端 state」を満たす場合のみ)。詳細フローは `../../use-cases/send-message.md` を参照 |

> Caller の MessageDispatch / Message に対する所有関係 (どの Caller の Dispatch に属する Message か) の検証は Dispatch BC の責務であり、Delivery BC の dispatcher は MessageDispatch の所有を再検証しない。snapshot の用途は「Caller が今この瞬間も Active か」のみに限定する。

# Snapshot 構築ルール (内部 ACL)

CallerManagement BC events の射影規則は以下のとおり。詳細な翻訳ロジックは `acl.md` で定義する。

| 受信 event (CallerManagement BC Published Language) | snapshot への反映 |
| - | - |
| CallerRegistered | snapshot を新規生成、`isActive = true` |
| CallerSuspended | `isActive = false` |
| CallerResumed | `isActive = true` |
| CallerRevoked | `isActive = false` |
| CallerArchived | `isActive = false` |
| CallerPiiPurged | snapshot 状態は変更しない (Delivery BC では PII を保持しないため) |
| CallerWebhookConfigured | snapshot 状態は変更しない (本 BC は Webhook URL を保持しないため) |
| CallerWebhookCleared | 同上 |
| CallerWebhookSecretRotated | 同上 |

# Shared Kernel 利用

| 利用箇所 | Shared Kernel 型 |
|---|---|
| identifier フィールド | `Identifier` (CallerIdentifier の基底、`../_shared-kernel/identifier.md`) |
| timeline フィールド | `Timeline` (`../_shared-kernel/instant-and-timeline.md`) |

# 関連

- CallerManagement BC の Caller 集約: `../caller-management/caller.md` (フル表現、本 BC からは直接参照しない)
- BC 跨ぎ参照ルール: `../README.md` §BC 跨ぎ参照ルール
- ADR-010 §10-4: ACL 配置ルール (送信 BC events 公開 + 受信 BC ACL 翻訳)
- 本 BC の翻訳ルール詳細: `acl.md`
