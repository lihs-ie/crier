module Crier.Kernel.IdentifierSpec (spec) where

import Crier.Kernel.Identifier (generate, parse, toText)
import Crier.Kernel.Validation
import Data.Text (pack)
import Data.Text qualified as Text
import Data.ULID (getULID)
import Test.Hspec (Spec, describe, expectationFailure, it, shouldBe)

spec :: Spec
spec = do
    describe "ULIDBasedIdentifier" $ do
        describe "generate" $ do
            it "returns new identifier." $ do
                identifier <- generate
                parse (toText identifier) `shouldBe` Right identifier

        describe "parse" $ do
            it "successfully returns ULIDBasedIdentifier with valid ulid text." $ do
                ulid <- getULID
                let input = Text.pack (show ulid)
                case parse input of
                    Left err -> expectationFailure ("Unexpected error: " <> show err)
                    Right identifier -> toText identifier `shouldBe` input

            it "unsuccessfully returns error with invalid ulid format." $ do
                case parse "invalid" of
                    Right _ -> expectationFailure "Unexpected error."
                    Left err -> case err of
                        (FormatViolation path expected) -> do
                            path `shouldBe` "Crier"
                            expected `shouldBe` "ULID"
                        _ -> expectationFailure "Unexpeted error."

        describe "toText" $ do
            it "returns ULID format text." $ do
                let expected = pack "01KR8C7F9Z0EA8D2BNGK8A1GT3"
                case parse expected of
                    Left _ -> expectationFailure "Unepxted error."
                    Right identifier -> do
                        expected `shouldBe` toText identifier
