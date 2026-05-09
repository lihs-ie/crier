# 識別子 (Identifier)

# コンテキスト

- 全 BC 横断の共通基盤
- 集約・エンティティ・ドメインイベントを一意に識別するための値オブジェクトの共通仕様

# 値オブジェクト

## 識別子 (Identifier)

すべての識別子型は以下の共通仕様を持つ抽象的な基盤型として扱う。具体型 (`MessageIdentifier` / `CallerIdentifier` 等) は各 BC の集約設計書で本基盤の仕様に従って定義する。

| フィールド名 | 論理名 | 型 | 保持数 | 備考 |
| - | - | - | - | - |
| value | 値 | 文字列 | 1 | ULID 形式 (Crockford Base32、26 文字、時刻順序保持) |

### 不変条件

- `value` は ULID 形式の 26 文字 (Crockford Base32 アルファベット `0-9A-HJKMNP-TV-Z`)
- `value` は 0 詰めされた状態で 26 文字を保つ (生成時にゼロパディングはしないが、入力受領時は形式検証で 26 文字を確認)
- 同一型同士の `value` 等値性で識別子の同一性を判定

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| generate | - | Identifier | ファクトリ | - | 生成時刻が単調増加 | 現在時刻と乱数から ULID を発行 |
| from | value: 文字列 | Identifier | ファクトリ | value が ULID 形式 | - | 既存の文字列から識別子を構築。形式違反時は ValidationError (FormatViolation) を返す |
| value | - | 文字列 | クエリ | - | - | 識別子の文字列表現を返す |
| equals | other: Identifier | 真偽値 | クエリ | - | - | value の同一性 |

## 各 BC で利用される具体識別子型

各 BC が以下の識別子型を本基盤の仕様に従って定義する。具体的な責務 (どの集約・エンティティを指すか) は各定義ファイルを参照。

| 識別子型 | 指す対象 | 定義ファイル |
|---|---|---|
| `MessageIdentifier` | Message 集約 | `../delivery/message.md` |
| `MessageDispatchIdentifier` | MessageDispatch 集約 | `../dispatch/message-dispatch.md` |
| `CallerIdentifier` | Caller 集約 | `../caller-management/caller.md` |
| `TemplateIdentifier` | Template 集約 | `../template-management/template.md` |
| `SuppressionListIdentifier` | SuppressionList 集約 (`(CallerIdentifier, Channel)` 複合鍵から導出) | `../suppression-and-opt-out/suppression-list.md` |
| `OptOutListIdentifier` | OptOutList 集約 (`(CallerIdentifier, Channel)` 複合鍵から導出) | `../suppression-and-opt-out/opt-out-list.md` |
| `EventIdentifier` | DomainEvent | 各 BC の `events.md` |

## 関連

- ADR-010 §10-3 (Shared Kernel 範囲)
- 既存命名規則 (CLAUDE.md): `XXXIdentifier` を用い、`XXXId` は使わない
