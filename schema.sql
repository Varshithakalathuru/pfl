-- ============================================================
--  Solar Analytics — PostgreSQL / TimescaleDB Schema
--  Drop-in replacement for the in-memory STM database.
--
--  Prerequisites:
--    CREATE EXTENSION IF NOT EXISTS timescaledb CASCADE;
-- ============================================================

-- ------------------------------------------------------------
--  Core readings table
-- ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS solar_readings (
    id            BIGSERIAL,
    recorded_at   TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    irradiance    DOUBLE PRECISION NOT NULL,   -- W/m²
    power_kw      DOUBLE PRECISION NOT NULL,   -- kW
    efficiency    DOUBLE PRECISION NOT NULL,   -- 0–1
    temperature   DOUBLE PRECISION NOT NULL,   -- °C
    cloud_factor  DOUBLE PRECISION NOT NULL,   -- 0–1
    sensor_id     TEXT            NOT NULL DEFAULT 'SIM-01',
    PRIMARY KEY (id, recorded_at)
);

-- Convert to a TimescaleDB hypertable (1-hour chunks)
SELECT create_hypertable(
    'solar_readings',
    'recorded_at',
    chunk_time_interval => INTERVAL '1 hour',
    if_not_exists       => TRUE
);

-- ------------------------------------------------------------
--  Indexes
-- ------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_solar_readings_sensor
    ON solar_readings (sensor_id, recorded_at DESC);

-- ------------------------------------------------------------
--  Continuous aggregate: 5-minute rollups
--  Materialised automatically by TimescaleDB
-- ------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS solar_5min
WITH (timescaledb.continuous) AS
SELECT
    time_bucket('5 minutes', recorded_at) AS bucket,
    sensor_id,
    AVG(irradiance)   AS avg_irradiance,
    MAX(irradiance)   AS max_irradiance,
    MIN(irradiance)   AS min_irradiance,
    AVG(power_kw)     AS avg_power_kw,
    SUM(power_kw) / 720.0 AS energy_kwh,   -- kW·(5 min / 60 min/h)
    AVG(efficiency)   AS avg_efficiency,
    AVG(temperature)  AS avg_temperature,
    COUNT(*)          AS sample_count
FROM solar_readings
GROUP BY bucket, sensor_id
WITH NO DATA;

-- Refresh policy: keep aggregate up-to-date every minute
SELECT add_continuous_aggregate_policy(
    'solar_5min',
    start_offset => INTERVAL '10 minutes',
    end_offset   => INTERVAL '30 seconds',
    schedule_interval => INTERVAL '1 minute',
    if_not_exists => TRUE
);

-- ------------------------------------------------------------
--  Hourly aggregate view (derived from 5-min)
-- ------------------------------------------------------------
CREATE MATERIALIZED VIEW IF NOT EXISTS solar_hourly
WITH (timescaledb.continuous) AS
SELECT
    time_bucket('1 hour', recorded_at) AS bucket,
    sensor_id,
    AVG(irradiance)   AS avg_irradiance,
    MAX(irradiance)   AS peak_irradiance,
    SUM(power_kw) / 3600.0 AS energy_kwh,
    AVG(efficiency)   AS avg_efficiency,
    AVG(temperature)  AS avg_temperature
FROM solar_readings
GROUP BY bucket, sensor_id
WITH NO DATA;

-- ------------------------------------------------------------
--  Retention policy: keep raw data for 30 days
-- ------------------------------------------------------------
SELECT add_retention_policy(
    'solar_readings',
    INTERVAL '30 days',
    if_not_exists => TRUE
);

-- ------------------------------------------------------------
--  Sample query helpers
-- ------------------------------------------------------------

-- Last 60 seconds of raw readings
-- SELECT * FROM solar_readings
--   WHERE recorded_at > NOW() - INTERVAL '60 seconds'
--   ORDER BY recorded_at DESC;

-- 5-minute averages for the last hour
-- SELECT * FROM solar_5min
--   WHERE bucket > NOW() - INTERVAL '1 hour'
--   ORDER BY bucket DESC;
