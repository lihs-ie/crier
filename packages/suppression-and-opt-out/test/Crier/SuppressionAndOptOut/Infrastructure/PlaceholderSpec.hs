module Crier.SuppressionAndOptOut.Infrastructure.PlaceholderSpec (spec) where

import Crier.SuppressionAndOptOut.Infrastructure.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
