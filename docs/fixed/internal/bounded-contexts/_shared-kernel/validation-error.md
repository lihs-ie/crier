# 検証エラー (ValidationError)

# コンテキスト

- 全 BC 横断の共通基盤
- 入力検証 (構造的検証) で発生するエラーの統一表現
- 一次ソース: `../../domains/common.md` §検証エラー

# 値オブジェクト

## 検証エラー (ValidationError)

入力検証 (フィールドの存在、範囲、形式) の失敗を表す variant 型。1 件の検証失敗ごとに 1 件の ValidationError を生成し、複数件の失敗は呼び出し側で集約する。

### バリアント

以下のいずれかを取る。

| variant | 引数 | 意味 |
| - | - | - |
| RequiredFieldMissing | path: 文字列 | 必須フィールドが未設定 |
| OutOfRange | path: 文字列, min: 整数, max: 整数, actual: 整数 | 数値範囲外 |
| LengthOutOfRange | path: 文字列, min: 整数, max: 整数, actual: 整数 | 文字列長範囲外 |
| FormatViolation | path: 文字列, expected: 文字列 | 形式不正 (例: 「ULID 形式」「HTTPS URL」) |
| RegexMismatch | path: 文字列, pattern: 文字列 | 正規表現不一致 |
| ChannelMismatch | expected: Channel, actual: Channel | チャネル種別不一致 |
| UnknownVariableName | path: 文字列, known: 文字列 (1..N) | テンプレート変数名が未宣言 |
| DuplicateVariable | path: 文字列, name: 文字列 | 同名変数の重複 |
| InvariantViolated | path: 文字列, description: 文字列 | 上記に当てはまらない複合不変条件違反 (使用は最小限に留める) |

### 振る舞い

| メソッド名 | 引数 | 戻り値 | 区分 | 事前条件 | 事後条件 | 説明 |
| - | - | - | - | - | - | - |
| path | - | 文字列 | クエリ | - | - | 該当フィールドのパス |

## 利用文脈

- 全 BC の入力検証 (Caller リクエスト / Operator リクエスト / Webhook payload) で発生する構造的エラーの表現に使う。
- BC 固有のドメイン拒否 (例: Dispatch BC の `RejectionReason.CallerInactive`、CallerManagement BC の `PurgeReason.OperatorOverride.note required`) は **ValidationError とは別の値オブジェクトとして BC ごと定義** する。
- 1 リクエスト中の複数失敗を集約する場合、呼び出し側で `1..N` の ValidationError コレクションを保持する。

## ValidationError と RejectionReason / CancellationReason / PurgeReason の使い分け

| 局面 | 使う型 |
|---|---|
| 入力構造の検証失敗 (必須欠落・形式違反・範囲外) | `ValidationError` (本ファイル) |
| ドメイン状態に起因する拒否 (Caller が Suspended、Template が Active でない) | BC ごとの `RejectionReason` |
| キャンセル指示の理由 | Dispatch BC の `CancellationReason` |
| PII 消去の理由 | CallerManagement BC の `PurgeReason` |

## 関連

- ADR-010 §10-3 (Shared Kernel 範囲、ValidationError は共有・他 3 種は BC ごと独自)
- `../../domains/common.md` §検証エラー (一次ソース)
