module Crier.TemplateManagement.Subscriber.PlaceholderSpec (spec) where

import Crier.TemplateManagement.Subscriber.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
