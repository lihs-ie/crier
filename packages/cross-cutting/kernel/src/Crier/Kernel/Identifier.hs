module Crier.Kernel.Identifier (
    ULIDBasedIdentifier,
    generate,
    parse,
    toText,
    value,
) where

import Crier.Kernel.Validation (ValidationError (FormatViolation, expected, path))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.ULID (ULID, getULID)
import Text.Read qualified as Read

newtype ULIDBasedIdentifier = ULIDBasedIdentifier {value :: ULID} deriving (Show, Eq, Ord)

generate :: IO ULIDBasedIdentifier
generate = ULIDBasedIdentifier <$> getULID

parse :: Text -> Either ValidationError ULIDBasedIdentifier
parse text = case Read.readMaybe (Text.unpack text) of
    Nothing -> Left $ FormatViolation {path = "Crier", expected = "ULID"}
    Just ulid -> Right (ULIDBasedIdentifier ulid)

toText :: ULIDBasedIdentifier -> Text
toText (ULIDBasedIdentifier value) = Text.pack (show value)
