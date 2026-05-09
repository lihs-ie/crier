module Main (main) where

import Crier.CallerManagement.Subscriber.Placeholder qualified as Sub

main :: IO ()
main = do
    putStrLn "crier-caller-management-sub-system-automatic-archive placeholder"
    print Sub.placeholder
