module Main (main) where

import Crier.Delivery.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-delivery-sub-message-cascade-cancel placeholder"
    print Sub.placeholder
