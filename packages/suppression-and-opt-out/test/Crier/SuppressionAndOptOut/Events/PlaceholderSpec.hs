module Crier.SuppressionAndOptOut.Events.PlaceholderSpec (spec) where

import Crier.SuppressionAndOptOut.Events.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
