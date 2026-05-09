module Crier.SuppressionAndOptOut.Capabilities.PlaceholderSpec (spec) where

import Crier.SuppressionAndOptOut.Capabilities.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
