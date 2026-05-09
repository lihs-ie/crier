module Crier.TemplateManagement.UseCase.PlaceholderSpec (spec) where

import Crier.TemplateManagement.UseCase.Placeholder (placeholder)
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "placeholder" $
        it "is unit" $
            placeholder `shouldBe` ()
