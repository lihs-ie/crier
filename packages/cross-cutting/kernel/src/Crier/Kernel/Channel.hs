module Crier.Kernel.Channel (
    Channel (..),
    name,
) where

import Data.Text (Text)

data Channel
    = Email
    | SMS
    | PushFCM
    | PushAPNs
    | LINE
    | Slack
    deriving (Eq, Ord, Show, Bounded)

name :: Channel -> Text
name = \case
    Email -> "Email"
    SMS -> "SMS"
    PushFCM -> "PushFCM"
    PushAPNs -> "PushAPNs"
    LINE -> "LINE"
    Slack -> "Slack"
