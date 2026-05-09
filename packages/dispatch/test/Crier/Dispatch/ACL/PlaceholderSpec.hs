module Crier.Dispatch.ACL.PlaceholderSpec (spec) where

import Crier.Dispatch.ACL.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
