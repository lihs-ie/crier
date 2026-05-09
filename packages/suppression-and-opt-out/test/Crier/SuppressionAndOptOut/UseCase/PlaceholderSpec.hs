module Crier.SuppressionAndOptOut.UseCase.PlaceholderSpec (spec) where

import Crier.SuppressionAndOptOut.UseCase.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
