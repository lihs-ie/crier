module Crier.CallerManagement.UseCase.PlaceholderSpec (spec) where

import Crier.CallerManagement.UseCase.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
