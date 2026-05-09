module Crier.CallerManagement.ACL.PlaceholderSpec (spec) where

import Crier.CallerManagement.ACL.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
