{-# LANGUAGE NoFieldSelectors #-}
{-# OPTIONS_GHC -Wno-partial-fields #-}

module Crier.Kernel.Validation (
    ValidationError (..),
) where

import Crier.Kernel.Channel (Channel)
import Data.Text (Text)

data ValidationError
    = RequiredFieldMissing
        { path :: Text
        }
    | OutOfRange
        { path :: Text
        , min :: Int
        , max :: Int
        , actual :: Int
        }
    | LengthOutOfRange
        { path :: Text
        , min :: Int
        , max :: Int
        , actual :: Int
        }
    | FormatViolation
        { path :: Text
        , expected :: Text
        }
    | RegexMismatch
        { path :: Text
        , format :: Text
        }
    | ChannelMismatch
        { expectedChannel :: Channel
        , actualChannel :: Channel
        }
    | UnknownVariableName
        { path :: Text
        , known :: [Text]
        }
    | DuplicateVariable
        { path :: Text
        , name :: Text
        }
    | InvariantViolated
        { path :: Text
        , description :: Text
        }
    deriving (Eq, Show)
