module Main (main) where

import Crier.WebhookIngestion.UseCase.Placeholder qualified as UC

main :: IO ()
main = do
    putStrLn "crier-webhook-ingestion-uc-handle-provider-webhook placeholder"
    print UC.placeholder
