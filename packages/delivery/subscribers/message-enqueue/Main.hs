module Main (main) where

import Crier.Delivery.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-delivery-sub-message-enqueue placeholder"
    print Sub.placeholder
