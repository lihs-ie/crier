# チャネル (Channel)

# コンテキスト

- 全 BC 横断の共通基盤
- 通知媒体を表す列挙型値オブジェクト
- 一次ソース: `../../domains/message.md` §チャネル

# 値オブジェクト

## チャネル (Channel)

通知の媒体を識別する列挙型。`Address` / `Sender` / `Content` の各 variant および `Message` 集約の `channel` フィールドが暗黙的にこの Channel に対応する。受信者の購読設定 (Subscription) や Suppression / OptOut リストの識別子もチャネル単位で参照する。

### バリアント

以下のいずれかを取る。

| variant | 意味 |
| - | - |
| Email | 電子メール |
| SMS | ショートメッセージ |
| PushFCM | Firebase Cloud Messaging によるプッシュ通知 |
| PushAPNs | Apple Push Notification service によるプッシュ通知 |
| LINE | LINE Messaging API |
| Slack | Slack Web API |

### 不変条件

- variant の追加・削除は ADR を必須とする (チャネル抽象を拡張する場合 CLAUDE.md「サポートする通知チャネル」と整合させる)

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| equals | other: Channel | 真偽値 | クエリ | - | - | variant の同一性 |
| name | - | 文字列 | クエリ | - | - | variant の名称を文字列で返す (例: `Email`、`PushFCM`) |

## 利用文脈

- **Delivery BC**: Message 集約の `channel` フィールド、Address / Sender / Content の variant 整合性
- **Dispatch BC**: MessageDispatch の各宛先の `channel` 検証
- **SuppressionAndOptOut BC**: SuppressionList / OptOutList 集約の識別子 `(CallerIdentifier, Channel)` の構成要素
- **CallerManagement BC**: Caller の Webhook 通知設定でチャネル別の通知制御
- **WebhookIngestion BC**: 外部プロバイダ → 内部 Channel への翻訳 (例: SendGrid → Email、Plivo → SMS)

## 関連

- ADR-010 §10-3 (Shared Kernel 範囲)
- ADR-005 (SuppressionList / OptOutList の `(CallerIdentifier, Channel)` 複合鍵)
- `../../domains/message.md` §チャネル (一次ソース)
- `../../CLAUDE.md` (プロジェクトの「サポートする通知チャネル」)
