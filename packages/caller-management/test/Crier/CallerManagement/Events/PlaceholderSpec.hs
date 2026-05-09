module Crier.CallerManagement.Events.PlaceholderSpec (spec) where

import Crier.CallerManagement.Events.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
