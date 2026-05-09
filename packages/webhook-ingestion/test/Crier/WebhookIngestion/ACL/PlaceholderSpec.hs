module Crier.WebhookIngestion.ACL.PlaceholderSpec (spec) where

import Crier.WebhookIngestion.ACL.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
