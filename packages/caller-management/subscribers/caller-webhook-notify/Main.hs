module Main (main) where

import Crier.CallerManagement.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-caller-management-sub-caller-webhook-notify placeholder"
    print Sub.placeholder
