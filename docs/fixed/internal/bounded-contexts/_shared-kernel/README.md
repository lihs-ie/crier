# Shared Kernel

ADR-010 §10-3 で確定した Shared Kernel の範囲を本ディレクトリに記述する。本ディレクトリの設計書は全 6 BC が共通で参照する基盤型・基盤値オブジェクトの仕様であり、BC ごとに重複定義しない。

## 含めるもの (中粒度)

以下の 6 種を Shared Kernel として共有する。

| 概念 | 定義ファイル | 一次ソース (論理モデル) |
|---|---|---|
| 識別子 (XXXIdentifier 共通基底) | `identifier.md` | (本ディレクトリで新規定義) |
| Instant / Timeline | `instant-and-timeline.md` | `../../domains/common.md` §タイムスタンプ §タイムライン |
| Channel | `channel.md` | `../../domains/message.md` §チャネル |
| ValidationError | `validation-error.md` | `../../domains/common.md` §検証エラー |
| Language / I18nMap / Timezone | `i18n.md` | `../../domains/common.md` §言語コード §言語マップ §タイムゾーン |

## 含めないもの (BC ごと独自定義)

ADR-010 §10-3 により、以下は Shared Kernel に **含めず** 各 BC の設計書で BC ごと独自定義する。

| 概念 | 一次ソース | 理由 |
|---|---|---|
| RejectionReason | `../../domains/common.md` §拒否理由 | variant が BC 文脈に依存 (Dispatch BC の検証拒否と他 BC のドメイン拒否を共有しない) |
| CancellationReason | `../../domains/common.md` §キャンセル理由 | variant が Dispatch BC のキャンセル文脈に固有 |
| PurgeReason | `../../domains/common.md` §消去理由 | variant が CallerManagement BC の PII 消去文脈に固有 (ADR-008) |
| 各集約の状態 enum | `../../domains/{aggregate}.md` 各 §状態 | 集約ごとに状態空間が独立 |
| 各集約のコマンド・イベント型 | `../../domains/events.md` および各 BC の `events.md` | ADR-010 §10-4 に従い各 BC の Published Language として `bounded-contexts/{bc}/events.md` で定義 |

## 利用ルール

- 本ディレクトリの設計書は全 BC から参照可能。
- BC ごとの設計書は本ディレクトリで定義された型を「自 BC 内のフィールド型として直接使う」ことができる。
- 本ディレクトリの定義を BC ごとに別表現に置き換えてはならない (Shared Kernel の意義を壊す)。
- 本ディレクトリの定義を変更する場合は ADR を起票し、影響を受ける全 BC の設計書を同 PR で更新する。

## 関連 ADR

- ADR-010 §10-3: Shared Kernel の範囲確定
- ADR-009: 6 BC の確定
