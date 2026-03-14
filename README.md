# ☀ Real-time Solar Irradiance and Generation Analytics
## A High-Performance Lazy-Evaluation Framework

> **Haskell · WAI/Warp · STM · TimescaleDB · Chart.js**

---

## Overview

This project implements a full-stack, production-grade solar analytics platform that demonstrates Haskell's **lazy evaluation** as a first-class architectural primitive — not just a language curiosity, but the backbone of an infinite-stream data pipeline.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                    Frontend (dashboard.html)                 │
│   Chart.js · Vanilla JS · Physics simulation mirror         │
│   Polls /api/live every second · rolling 60s window         │
└───────────────────────────┬─────────────────────────────────┘
                            │ HTTP/JSON  (CORS enabled)
┌───────────────────────────▼─────────────────────────────────┐
│               Backend — Haskell (GHC 9.x)                   │
│                                                              │
│  Main.hs ──▶ WAI/Warp HTTP server (port 8080)               │
│               ├── /api/live    → latest reading              │
│               ├── /api/history → last 60 rows               │
│               ├── /api/stats  → aggregate analytics         │
│               └── /api/status → uptime / stream depth       │
│                                                              │
│  SolarSimulator.hs ── pure physics model (no IO)            │
│  LazyPipeline.hs   ── infinite lazy streams, Welford stats  │
│  Database.hs       ── STM TVar ring-buffer (1440 rows)      │
└───────────────────────────┬─────────────────────────────────┘
                            │ STM atomically
┌───────────────────────────▼─────────────────────────────────┐
│           Database Layer                                     │
│                                                              │
│  In-memory: STM TVar [SolarReading]  (default)             │
│  Production: PostgreSQL + TimescaleDB (schema.sql)          │
│    · Hypertable: solar_readings (1-hour chunks)             │
│    · Continuous aggregate: solar_5min (5-min rollups)       │
│    · Continuous aggregate: solar_hourly                     │
│    · Retention policy: 30 days raw, indefinite aggregates   │
└─────────────────────────────────────────────────────────────┘
```

---

## Lazy Evaluation — Core Design

### The Infinite Stream

```haskell
-- LazyPipeline.hs
lazySolarStream :: Int -> UTCTime -> [SolarReading]
lazySolarStream seed t =
  let reading = simulateReading seed t
      next    = lazySolarStream (lcg seed) (addUTCTime 1 t)
  in reading : next   -- ← 'next' is a thunk, NOT yet evaluated
```

This creates an **infinite list** where each element is a *thunk* (unevaluated closure). The Haskell runtime evaluates only the elements actually demanded downstream.

### On-demand Consumption

```haskell
-- Main.hs — sensor loop
let stream    = lazySolarStream seed t   -- infinite, O(1) to create
    processed = takeLazy 1 stream        -- force exactly 1 thunk
    reading   = head processed           -- pattern-match: force now
```

### Memory Complexity

| Operation | Memory |
|-----------|--------|
| Create infinite stream | O(1) |
| Force n elements | O(n) |
| Rolling statistics (Welford) | O(1) |
| STM ring-buffer | O(maxRows) = O(1440) |

### Welford Online Algorithm

```haskell
rollingStats :: [SolarReading] -> StreamStats
rollingStats = foldl' step initial
  where
    step !acc r =
      let x     = irradiance r
          n'    = ssCount acc + 1
          delta = x - ssMean acc
          mean' = ssMean acc + delta / fromIntegral n'
      in acc { ssCount = n', ssMean = mean', ... }
```

Strict accumulator (`!acc`, `BangPatterns`) prevents space leaks while the *spine* of the input list remains lazy.

---

## Solar Physics Model

`SolarSimulator.hs` implements a pure, deterministic model:

| Component | Model |
|-----------|-------|
| Diurnal GHI | Gaussian bell-curve, peak 1000 W/m² at solar noon |
| Cloud stochasticity | Pseudo-random factor ∈ [0.3, 1.0] |
| Panel temperature | NOCT approximation: T_panel = T_ambient + GHI × 0.03 |
| Efficiency | Silicon temperature coefficient: −0.45 %/°C above 25 °C STC |
| Power output | P = GHI × A × η / 1000 (100 m² array) |

---

## Getting Started

### Prerequisites

- GHC ≥ 9.4 (or Stack/Cabal)
- (Optional) PostgreSQL 14+ with TimescaleDB extension

### Build & Run (Backend)

```bash
# With Stack
cd backend
stack build
stack exec solar-analytics

# With Cabal
cd backend
cabal build
cabal run solar-analytics
```

Server starts on **http://localhost:8080**

### Frontend

Open `frontend/dashboard.html` directly in a browser.

The dashboard runs a full physics simulation client-side (mirroring the Haskell model) so it works standalone without the backend, and additionally polls the Haskell API when available.

### Database (PostgreSQL + TimescaleDB)

```bash
# Create database
createdb solar_analytics

# Enable TimescaleDB
psql solar_analytics -c "CREATE EXTENSION IF NOT EXISTS timescaledb CASCADE;"

# Apply schema
psql solar_analytics -f database/schema.sql
```

To connect the Haskell backend to PostgreSQL, replace `Database.hs`'s STM implementation with `postgresql-simple` calls using the same interface.

---

## API Reference

| Endpoint | Method | Description |
|----------|--------|-------------|
| `/api/live` | GET | Latest reading: irradiance, power, efficiency, temperature, cloud_factor |
| `/api/history` | GET | Last 60 readings (newest first) |
| `/api/stats` | GET | Aggregates: mean/max/min GHI, total energy (kWh), mean efficiency |
| `/api/status` | GET | Uptime, total readings, lazy stream depth |

All responses: `Content-Type: application/json`, CORS `*`.

### Example `/api/live` Response

```json
{
  "timestamp":     "2025-03-14T10:23:45Z",
  "irradiance":    823.4,
  "power_kw":      15.21,
  "efficiency":    0.1851,
  "temperature":   49.7,
  "cloud_factor":  0.8234,
  "lazy_stream_len": 142
}
```

---

## Project Structure

```
solar-project/
├── backend/
│   ├── Main.hs              # WAI/Warp HTTP server + sensor loop
│   ├── SolarSimulator.hs    # Pure physics model (no IO)
│   ├── LazyPipeline.hs      # Infinite lazy streams + combinators
│   ├── Database.hs          # STM ring-buffer (TimescaleDB interface)
│   ├── solar-analytics.cabal
│   └── stack.yaml
├── frontend/
│   └── dashboard.html       # Live dashboard (Chart.js)
├── database/
│   └── schema.sql           # TimescaleDB schema + aggregates
└── README.md
```

---

## Key Haskell Concepts Demonstrated

| Concept | Where | Why |
|---------|-------|-----|
| **Lazy evaluation** | `LazyPipeline.hs` | Infinite stream without memory blowup |
| **Thunks** | `lazySolarStream` | Unevaluated closures for future readings |
| **Bang patterns** | `rollingStats` | Force strict accumulator to avoid space leaks |
| **STM** | `Database.hs`, `Main.hs` | Lock-free concurrent shared state |
| **Purity** | `SolarSimulator.hs` | Deterministic, testable, no IO needed |
| **Type classes** | `ToJSON` instances | Generic JSON serialisation |
| **foldl'** | `rollingStats` | Strict fold over lazy list spine |

---

## License

MIT
