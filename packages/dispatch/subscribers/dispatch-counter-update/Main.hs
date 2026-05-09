module Main (main) where

import Crier.Dispatch.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-dispatch-sub-dispatch-counter-update placeholder"
    print Sub.placeholder
