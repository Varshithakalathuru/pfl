{-# LANGUAGE DeriveGeneric #-}

-- | SolarSimulator.hs
--
-- Physics-based simulation of a photovoltaic sensor array.
-- Models diurnal irradiance curves, cloud stochasticity,
-- temperature coefficients, and panel efficiency degradation.

module SolarSimulator
  ( SolarReading(..)
  , simulateReading
  , emptySolarReading
  ) where

import           Data.Aeson       (ToJSON)
import           Data.Time.Clock  (UTCTime)
import           Data.Time.Format (formatTime, defaultTimeLocale)
import           GHC.Generics     (Generic)

-- ─────────────────────────────────────────────
--  Data types
-- ─────────────────────────────────────────────

data SolarReading = SolarReading
  { timestamp   :: !String    -- ISO-8601 string for JSON friendliness
  , irradiance  :: !Double    -- W/m²  (Global Horizontal Irradiance)
  , powerKW     :: !Double    -- kW output
  , efficiency  :: !Double    -- 0–1 panel efficiency
  , temperature :: !Double    -- °C  panel temperature
  , cloudFactor :: !Double    -- 0–1  (1 = clear sky)
  } deriving (Show, Generic)

instance ToJSON SolarReading

emptySolarReading :: SolarReading
emptySolarReading = SolarReading "" 0 0 0 25 1

-- ─────────────────────────────────────────────
--  Physics simulation
-- ─────────────────────────────────────────────

-- | Pure function: given a seed (for pseudo-randomness) and a timestamp,
--   produce one SolarReading.  No IO required — fully deterministic and
--   referentially transparent, making it easy to test and compose lazily.
simulateReading :: Int -> UTCTime -> SolarReading
simulateReading seed t = SolarReading
  { timestamp   = formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ" t
  , irradiance  = ghi
  , powerKW     = pw
  , efficiency  = eff
  , temperature = temp
  , cloudFactor = cf
  }
  where
    -- ── Pseudo-random helpers (LCG, no IO) ───────────────────────
    r1 = lcg seed
    r2 = lcg r1
    r3 = lcg r2
    r4 = lcg r3

    norm :: Int -> Double        -- map LCG output to [0,1]
    norm x = fromIntegral (abs x `mod` 10000) / 10000.0

    -- ── Diurnal model ─────────────────────────────────────────────
    -- Fake "hour" derived from seed, cycling 0–23
    hourOfDay :: Double
    hourOfDay = fromIntegral (abs seed `mod` 24)

    -- Bell-curve centred on solar noon (12:00), peak 1000 W/m²
    clearSkyGHI :: Double
    clearSkyGHI = max 0 $
      1000.0 * exp (negate ((hourOfDay - 12.0)^2) / (2 * 4.0^2))

    -- ── Cloud stochasticity ───────────────────────────────────────
    cf :: Double
    cf = 0.3 + 0.7 * norm r1      -- cloud factor ∈ [0.3, 1.0]

    -- ── Global Horizontal Irradiance ──────────────────────────────
    ghi :: Double
    ghi = clearSkyGHI * cf

    -- ── Temperature model ─────────────────────────────────────────
    -- Ambient ~25 °C ± 10 °C, panel heats under irradiance
    ambient :: Double
    ambient = 25.0 + 10.0 * (norm r2 * 2 - 1)

    temp :: Double
    temp = ambient + ghi * 0.03   -- NOCT approximation

    -- ── Efficiency with temperature coefficient ───────────────────
    -- Silicon panels lose ~0.45 %/°C above 25 °C STC
    baseEff :: Double
    baseEff = 0.195

    tempCoeff :: Double
    tempCoeff = -0.0045

    eff :: Double
    eff = max 0.05 $ baseEff + tempCoeff * (temp - 25.0)
           + 0.005 * norm r3       -- slight soiling/dust noise

    -- ── Power output ──────────────────────────────────────────────
    -- 100 m² panel area
    panelArea :: Double
    panelArea = 100.0

    pw :: Double
    pw = ghi * panelArea * eff / 1000.0   -- convert W → kW

-- ─────────────────────────────────────────────
--  LCG (Linear Congruential Generator)
--  Knuth constants — fast, pure, no IO
-- ─────────────────────────────────────────────
lcg :: Int -> Int
lcg x = x * 6364136223846793005 + 1442695040888963407
