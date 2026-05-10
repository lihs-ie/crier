module Crier.Kernel.Timeline (
    Timeline,
    createdAt,
    updatedAt,
    newTimeline,
) where

import Crier.Kernel.Validation (ValidationError (..))

import Data.Time (UTCTime)

data Timeline = Timeline
    { createdAt :: UTCTime
    , updatedAt :: UTCTime
    }
    deriving (Show, Eq)

newTimeline :: UTCTime -> UTCTime -> Either ValidationError Timeline
newTimeline createdAt updatedAt
    | createdAt > updatedAt =
        Left
            InvariantViolated
                { path = "Timeline"
                , description = "createdAt must be on or before updatedAt"
                }
    | otherwise = Right (Timeline createdAt updatedAt)
