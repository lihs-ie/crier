module Crier.Dispatch.Infrastructure.PlaceholderSpec (spec) where

import Crier.Dispatch.Infrastructure.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
