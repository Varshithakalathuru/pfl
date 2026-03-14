{-# LANGUAGE DeriveGeneric  #-}
{-# LANGUAGE BangPatterns   #-}

-- | Database.hs
--
-- Thread-safe in-memory time-series store using STM (Software Transactional Memory).
-- In production, replace the TVar with calls to PostgreSQL via postgresql-simple
-- or TimescaleDB via the same driver.
--
-- The module exposes the same interface either way, so swapping backends
-- requires changing only this file.

module Database
  ( Database
  , initDatabase
  , insertReading
  , getRecentReadings
  , computeAggregates
  , AggregateStats(..)
  ) where

import           Control.Concurrent.STM
import           Data.Aeson             (ToJSON)
import           Data.List              (foldl', minimumBy, maximumBy)
import           Data.Ord               (comparing)
import           GHC.Generics           (Generic)
import           SolarSimulator         (SolarReading(..))

-- ─────────────────────────────────────────────
--  Database type
-- ─────────────────────────────────────────────

-- | Ring-buffer of the last N readings, held in a TVar for lock-free
--   concurrent access via STM.
newtype Database = Database (TVar [SolarReading])

maxRows :: Int
maxRows = 1440    -- 24 h × 60 readings/min at 1 Hz ≈ 1440

-- ─────────────────────────────────────────────
--  Lifecycle
-- ─────────────────────────────────────────────

initDatabase :: IO Database
initDatabase = do
  tv <- newTVarIO []
  putStrLn "[DB]  In-memory STM ring-buffer initialised (capacity: 1 440 rows)"
  pure (Database tv)

-- ─────────────────────────────────────────────
--  Write
-- ─────────────────────────────────────────────

-- | Append a reading; evict the oldest entry when the buffer is full.
--   STM guarantees this is atomic and composable.
insertReading :: Database -> SolarReading -> IO ()
insertReading (Database tv) r = atomically $
  modifyTVar' tv $ \rows ->
    let rows' = r : rows
    in if length rows' > maxRows then init rows' else rows'

-- ─────────────────────────────────────────────
--  Read
-- ─────────────────────────────────────────────

-- | Return the N most recent readings (newest first).
getRecentReadings :: Database -> Int -> IO [SolarReading]
getRecentReadings (Database tv) n = take n <$> readTVarIO tv

-- ─────────────────────────────────────────────
--  Aggregations
-- ─────────────────────────────────────────────

data AggregateStats = AggregateStats
  { aggCount      :: !Int
  , aggMeanGHI    :: !Double
  , aggMaxGHI     :: !Double
  , aggMinGHI     :: !Double
  , aggMeanPower  :: !Double
  , aggTotalEnergy:: !Double   -- kWh  (assuming 1-second intervals)
  , aggMeanEff    :: !Double
  , aggMeanTemp   :: !Double
  } deriving (Show, Generic)

instance ToJSON AggregateStats

computeAggregates :: Database -> IO AggregateStats
computeAggregates (Database tv) = do
  rows <- readTVarIO tv
  pure $ case rows of
    [] -> AggregateStats 0 0 0 0 0 0 0 0
    _  ->
      let n        = length rows
          ghi      = map irradiance rows
          pw       = map powerKW rows
          eff      = map efficiency rows
          tmp      = map temperature rows
          mean xs  = sum xs / fromIntegral (length xs)
          -- total energy: each reading represents 1 second → kWh = kW·s / 3600
          totEnergy= sum pw / 3600.0
      in AggregateStats
           { aggCount       = n
           , aggMeanGHI     = mean ghi
           , aggMaxGHI      = maximum ghi
           , aggMinGHI      = minimum ghi
           , aggMeanPower   = mean pw
           , aggTotalEnergy = totEnergy
           , aggMeanEff     = mean eff
           , aggMeanTemp    = mean tmp
           }
