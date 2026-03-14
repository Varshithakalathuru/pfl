{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE DeriveGeneric     #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Main where

import           Control.Concurrent         (forkIO, threadDelay)
import           Control.Concurrent.STM
import           Control.Exception          (SomeException, catch, evaluate)
import           Control.Monad              (forever, forM_, when)
import           Data.Aeson                 (ToJSON, encode, object, (.=))
import           Data.IORef
import           Data.List                  (foldl')
import           Data.Time.Clock            (UTCTime, getCurrentTime)
import           Data.Time.Format           (formatTime, defaultTimeLocale)
import           GHC.Generics               (Generic)
import           Network.HTTP.Types         (status200, status404, hContentType)
import           Network.Wai
import           Network.Wai.Handler.Warp   (run)
import           System.IO                  (hSetBuffering, stdout, BufferMode(..))

import           SolarSimulator
import           LazyPipeline
import           Database

-- ─────────────────────────────────────────────
--  Entry Point
-- ─────────────────────────────────────────────

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  putStrLn "╔══════════════════════════════════════════════════════╗"
  putStrLn "║   Solar Irradiance & Generation Analytics Engine     ║"
  putStrLn "║   Haskell Lazy-Evaluation Framework  v1.0.0          ║"
  putStrLn "╚══════════════════════════════════════════════════════╝"

  -- Initialise shared state
  stateVar <- newTVarIO initialAppState

  -- Initialise in-memory database
  db <- initDatabase

  -- Start background sensor simulation
  _ <- forkIO $ sensorLoop stateVar db

  putStrLn "[INFO] HTTP server listening on port 8080"
  run 8080 (app stateVar db)

-- ─────────────────────────────────────────────
--  WAI Application / Router
-- ─────────────────────────────────────────────

app :: TVar AppState -> Database -> Application
app stateVar db req respond = do
  let path = pathInfo req
  case path of
    []               -> serveIndex respond
    ["api","status"] -> serveStatus stateVar respond
    ["api","live"]   -> serveLive stateVar respond
    ["api","history"]-> serveHistory db respond
    ["api","stats"]  -> serveStats db respond
    _                -> respond $ responseLBS status404
                          [(hContentType,"application/json")]
                          "{\"error\":\"Not Found\"}"

-- ─────────────────────────────────────────────
--  Handlers
-- ─────────────────────────────────────────────

serveIndex :: (Response -> IO ResponseReceived) -> IO ResponseReceived
serveIndex respond = respond $ responseLBS status200
  [(hContentType,"text/plain")]
  "Solar Analytics API — see /api/live, /api/history, /api/stats"

serveStatus :: TVar AppState -> (Response -> IO ResponseReceived) -> IO ResponseReceived
serveStatus stateVar respond = do
  st <- readTVarIO stateVar
  respond $ responseJSON status200 $ object
    [ "uptime"          .= uptime st
    , "totalReadings"   .= totalReadings st
    , "status"          .= ("running" :: String)
    ]

serveLive :: TVar AppState -> (Response -> IO ResponseReceived) -> IO ResponseReceived
serveLive stateVar respond = do
  st <- readTVarIO stateVar
  let r = latestReading st
  respond $ responseJSON status200 $ object
    [ "timestamp"       .= timestamp r
    , "irradiance"      .= irradiance r
    , "power_kw"        .= powerKW r
    , "efficiency"      .= efficiency r
    , "temperature"     .= temperature r
    , "cloud_factor"    .= cloudFactor r
    , "lazy_stream_len" .= lazyStreamLen st
    ]

serveHistory :: Database -> (Response -> IO ResponseReceived) -> IO ResponseReceived
serveHistory db respond = do
  rows <- getRecentReadings db 60
  respond $ responseJSON status200 rows

serveStats :: Database -> (Response -> IO ResponseReceived) -> IO ResponseReceived
serveStats db respond = do
  stats <- computeAggregates db
  respond $ responseJSON status200 stats

-- ─────────────────────────────────────────────
--  Sensor Loop (background thread)
-- ─────────────────────────────────────────────

sensorLoop :: TVar AppState -> Database -> IO ()
sensorLoop stateVar db = do
  seed <- newIORef (42 :: Int)
  forever $ do
    t  <- getCurrentTime
    s  <- readIORef seed
    -- Generate an infinite lazy stream, evaluate only what we need
    let stream    = lazySolarStream s t        -- infinite lazy list
        processed = takeLazy 1 stream          -- lazy: only 1 element forced
        reading   = head processed
    insertReading db reading
    atomically $ modifyTVar' stateVar $ \st -> st
      { latestReading   = reading
      , totalReadings   = totalReadings st + 1
      , lazyStreamLen   = lazyStreamLen st + 1
      , uptime          = totalReadings st + 1   -- proxy
      }
    writeIORef seed (s + 1)
    threadDelay 1_000_000   -- 1 second

-- ─────────────────────────────────────────────
--  App State
-- ─────────────────────────────────────────────

data AppState = AppState
  { latestReading  :: SolarReading
  , totalReadings  :: Int
  , lazyStreamLen  :: Int
  , uptime         :: Int
  } deriving (Show)

initialAppState :: AppState
initialAppState = AppState
  { latestReading  = emptySolarReading
  , totalReadings  = 0
  , lazyStreamLen  = 0
  , uptime         = 0
  }

-- ─────────────────────────────────────────────
--  Helper
-- ─────────────────────────────────────────────

responseJSON :: ToJSON a => Network.HTTP.Types.Status -> a -> Response
responseJSON st body = responseLBS st
  [ (hContentType, "application/json")
  , ("Access-Control-Allow-Origin", "*")
  ] (encode body)
