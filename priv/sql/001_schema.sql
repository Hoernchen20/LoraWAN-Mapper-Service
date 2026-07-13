-- Schema for lorawan_mapper. Idempotent - executed on every startup of the
-- lorawan_mapper_db connection.

CREATE TABLE IF NOT EXISTS devices (
    dev_eui         TEXT PRIMARY KEY,
    device_name     TEXT,
    application_id  TEXT,
    first_seen      TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_seen       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS uplinks (
    id              BIGSERIAL PRIMARY KEY,
    dev_eui         TEXT NOT NULL REFERENCES devices(dev_eui),
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    f_cnt           INTEGER,
    f_port          INTEGER,
    latitude        DOUBLE PRECISION,
    longitude       DOUBLE PRECISION,
    altitude_m      INTEGER,
    satellites      SMALLINT,
    gps_fix_valid   BOOLEAN NOT NULL,
    -- Maximum over all rxInfo entries of the uplink, for simple
    -- "signal strength over time" panels per device without a join.
    best_rssi       SMALLINT,
    best_snr        REAL,
    gateway_count   SMALLINT
);

CREATE INDEX IF NOT EXISTS uplinks_dev_eui_received_at_idx
    ON uplinks (dev_eui, received_at DESC);

-- One row per gateway that received an uplink (from rxInfo).
-- Enables gateway coverage analysis instead of just an aggregated best value.
CREATE TABLE IF NOT EXISTS gateway_receptions (
    id              BIGSERIAL PRIMARY KEY,
    uplink_id       BIGINT NOT NULL REFERENCES uplinks(id) ON DELETE CASCADE,
    gateway_id      TEXT NOT NULL,
    rssi            SMALLINT,
    snr             REAL,
    -- only set if the gateway reports its own location (rxInfo[].location)
    gw_latitude     DOUBLE PRECISION,
    gw_longitude    DOUBLE PRECISION,
    gw_altitude_m   DOUBLE PRECISION
);

CREATE INDEX IF NOT EXISTS gateway_receptions_uplink_idx
    ON gateway_receptions (uplink_id);
CREATE INDEX IF NOT EXISTS gateway_receptions_gateway_idx
    ON gateway_receptions (gateway_id, id);

-- Current position per device (valid GPS fixes only) for the Grafana Geomap.
CREATE OR REPLACE VIEW latest_positions AS
SELECT DISTINCT ON (dev_eui)
    dev_eui, received_at, latitude, longitude, altitude_m, satellites,
    best_rssi, best_snr
FROM uplinks
WHERE gps_fix_valid
ORDER BY dev_eui, received_at DESC;

-- Per-gateway reception at device positions (valid GPS fixes only) for a
-- coverage Geomap panel, filterable/colorable by gateway and RSSI.
CREATE OR REPLACE VIEW gateway_coverage AS
SELECT
    gr.gateway_id,
    u.dev_eui,
    u.received_at,
    u.latitude,
    u.longitude,
    gr.rssi,
    gr.snr
FROM gateway_receptions gr
JOIN uplinks u ON u.id = gr.uplink_id
WHERE u.gps_fix_valid;
