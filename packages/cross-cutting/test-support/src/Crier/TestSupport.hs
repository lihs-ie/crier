{- | 全 Bounded Context の test-suite で共通利用するテストヘルパ。

  本 module は外部 library "Forger" を再 export するだけの薄い entry point。
  各 BC 側 test-suite は @crier-test-support@ を build-depends に追加し、
  @import Crier.TestSupport@ 1 行で forger の API + 今後本 package に集約する
  crier 固有の test fixture (例: @MessageDispatchIdentifier@ の Mold 等) を
  まとめて取得できる。

  == 配置方針 (cross-cutting-implementation-spec.md 関連)

  * 本 package は ADR-013 §13-1 確定の横断 4 packages に追加される 5 つ目の
    cross-cutting library として位置付ける (test 専用)。
  * @crier-kernel@ には test 専用 helper を含めない (kernel は production
    バイナリ全体が依存するため)。 test 限定の依存は本 package に集約する。
  * 本 package が再 export する @Forger.*@ の安定性は forger 側に追従する。
    forger の major bump 時は本 package も同時に build-depends を更新する。

  == 使用例

  @
  import Crier.TestSupport

  -- 例: ランダムな MessageDispatchIdentifier を生成
  identifier <- forge (...) Nothing
  @
-}
module Crier.TestSupport (
    -- * Forger 再 export
    module Forger,
) where

import Forger
