{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE DeriveGeneric #-}

-- | LazyPipeline.hs
--
-- Demonstrates Haskell's lazy evaluation for processing potentially
-- infinite streams of solar irradiance data efficiently.
-- Only the elements actually consumed are ever computed.

module LazyPipeline
  ( lazySolarStream
  , takeLazy
  , windowAverage
  , filterAboveThreshold
  , mapIrradianceToPower
  , rollingStats
  , StreamStats(..)
  ) where

import           Data.Aeson       (ToJSON)
import           Data.List        (foldl')
import           Data.Time.Clock  (UTCTime, addUTCTime, NominalDiffTime)
import           GHC.Generics     (Generic)
import           SolarSimulator   (SolarReading(..), simulateReading)

-- ─────────────────────────────────────────────
--  Core: Infinite lazy stream
-- ─────────────────────────────────────────────

-- | Generate an infinite lazy stream of SolarReadings.
--   Haskell's laziness guarantees that only demanded elements
--   are ever evaluated — no memory blowup for infinite streams.
lazySolarStream :: Int -> UTCTime -> [SolarReading]
lazySolarStream seed t =
  let reading = simulateReading seed t
      next    = lazySolarStream (seed * 6364136223846793005 + 1442695040888963407)
                                (addUTCTime 1 t)
  -- cons is lazy: 'next' is a thunk, not yet evaluated
  in reading : next

-- ─────────────────────────────────────────────
--  Lazy combinators
-- ─────────────────────────────────────────────

-- | Take n elements — forces only those n thunks.
takeLazy :: Int -> [a] -> [a]
takeLazy = take   -- built-in, already lazy

-- | Sliding window average over irradiance.
--   Operates on a (potentially large) lazy list without loading it all.
windowAverage :: Int -> [SolarReading] -> [Double]
windowAverage n xs
  | length window < n = []
  | otherwise         = avg (map irradiance window)
                          : windowAverage n (tail xs)
  where
    window = take n xs
    avg vs = sum vs / fromIntegral (length vs)

-- | Lazy filter — only readings above a threshold pass downstream.
filterAboveThreshold :: Double -> [SolarReading] -> [SolarReading]
filterAboveThreshold t = filter (\r -> irradiance r > t)

-- | Map irradiance (W/m²) to estimated power output (kW)
--   Panel area = 100 m², base efficiency 20 %
mapIrradianceToPower :: [SolarReading] -> [Double]
mapIrradianceToPower = map powerKW

-- ─────────────────────────────────────────────
--  Rolling statistics (strict accumulator, lazy spine)
-- ─────────────────────────────────────────────

data StreamStats = StreamStats
  { ssCount  :: !Int
  , ssMean   :: !Double
  , ssMin    :: !Double
  , ssMax    :: !Double
  , ssStdDev :: !Double
  } deriving (Show, Generic)

instance ToJSON StreamStats

-- Welford's online algorithm — O(1) memory regardless of stream length
rollingStats :: [SolarReading] -> StreamStats
rollingStats = foldl' step initial
  where
    initial = StreamStats 0 0 1e9 (-1e9) 0

    step !acc r =
      let x     = irradiance r
          n'    = ssCount acc + 1
          delta = x - ssMean acc
          mean' = ssMean acc + delta / fromIntegral n'
          delta2= x - mean'
          m2'   = ssStdDev acc + delta * delta2   -- reuse field for M2
          mn'   = min (ssMin acc) x
          mx'   = max (ssMax acc) x
      in StreamStats n' mean' mn' mx' m2'

-- | Finalise std-dev from accumulated M2
finaliseStdDev :: StreamStats -> StreamStats
finaliseStdDev s
  | ssCount s < 2 = s { ssStdDev = 0 }
  | otherwise     = s { ssStdDev = sqrt (ssStdDev s / fromIntegral (ssCount s - 1)) }
