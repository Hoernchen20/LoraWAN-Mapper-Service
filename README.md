# lorawan_mapper

Erlang/OTP service for the [LoraWAN-Mapper](https://github.com/Hoernchen20/LoraWAN-Mapper)
GPS tracker: receives ChirpStack uplinks via MQTT, validates the JSON
envelope and GPS fix validity, and writes device position as well as
signal strength (RSSI/SNR, per receiving gateway) to Postgres. Visualization
is done via Grafana (see [grafana/README.md](grafana/README.md)) directly
on the Postgres database.

## Requirements

- Erlang/OTP **27 or newer** (uses the built-in `json` module, no external
  JSON dependency)
- [rebar3](https://rebar3.org)
- Postgres server
- ChirpStack with the MQTT integration enabled (uplink topic
  `application/{applicationId}/device/{devEui}/event/up`)

## Build & tests

```sh
rebar3 compile
rebar3 eunit
```

`emqtt`'s optional QUIC transport (`quicer`/`snabbkaffe`) does not compile
with recent OTP releases (it clashes with the `maybe` keyword enabled by
default since OTP 25). `rebar.config.script` therefore disables it
automatically (`BUILD_WITHOUT_QUIC=1`) - we only need TCP/TLS MQTT, so this
is not a loss of functionality.

## Configuration

All settings live exclusively in [`config/sys.config`](config/sys.config):

- `mqtt` - host/port/TLS of the ChirpStack MQTT broker, topic, credentials
- `fport_codecs` - mapping fPort -> payload codec module. Further device
  types with a different payload format are added here (implement the
  `lorawan_mapper_codec` behaviour, add an entry) without touching the
  uplink handler.
- `postgres` - connection details of the target database

The TLS default for MQTT is deliberately simple (`verify_none`) - for
production, set `cacertfile` in `ssl_opts` and switch to `verify_peer`.

The database schema (`priv/sql/001_schema.sql`) is applied automatically on
connection setup (idempotent, `CREATE TABLE IF NOT EXISTS`) - no separate
migration step needed, an empty database with the user configured under
`postgres.username`/`postgres.password` is enough.

## Running locally

```sh
rebar3 shell
```

uses `config/sys.config`. For the local test setup without a real
ChirpStack/Postgres server, `config/sys.config.dev` is available (Mosquitto
without TLS on 1883, see next section):

```sh
rebar3 shell --config config/sys.config.dev
```

## Building & running a release

```sh
make release   # rebar3 as prod release
make run       # runs the release in the foreground
```

The production artifact is then available under
`_build/prod/rel/lorawan_mapper/bin/lorawan_mapper` with the usual commands
(`start`, `stop`, `daemon`, `console`, `ping`).

## Local test setup (Postgres + Mosquitto)

```sh
docker-compose up -d
rebar3 shell --config config/sys.config.dev
```

Send a test uplink (base64 payload = 12-byte GPS structure of the
LoraWAN-Mapper, see below):

```sh
mosquitto_pub -h localhost -p 1883 \
  -t "application/1/device/aabbccddeeff0011/event/up" \
  -m '{"time":"2024-01-01T12:00:00Z","deviceInfo":{"devEui":"aabbccddeeff0011","deviceName":"tracker-1","applicationId":"1"},"fPort":2,"fCnt":1,"data":"gOpNH9Bw/QciAAkB","rxInfo":[{"gatewayId":"gw-1","rssi":-82,"snr":7.2},{"gatewayId":"gw-2","rssi":-95,"snr":1.5}]}'
```

Then check Postgres:

```sh
docker exec -it $(docker-compose ps -q postgres) \
  psql -U lorawan_mapper -d lorawan_mapper \
  -c "SELECT * FROM latest_positions;" \
  -c "SELECT * FROM gateway_coverage;"
```

This setup has been verified end-to-end: a valid uplink creates the device
and writes position + best_rssi/best_snr as well as one entry per receiving
gateway; malformed JSON, empty `rxInfo`, and unknown `fPort`s are dropped
and logged without affecting the service; a longer Postgres/broker outage
leads to repeated connection retries (fixed backoff,
`reconnect_interval_ms`) instead of a crash loop.

## Payload format (fPort 2, GPS tracker)

12 bytes, little-endian (see `src/lorawan_mapper_codec_gps_tracker.erl`):

| Field      | Bytes | Type   | Details                      |
|------------|-------|--------|-------------------------------|
| Latitude   | 0-3   | int32  | degrees * 1e7                 |
| Longitude  | 4-7   | int32  | degrees * 1e7                 |
| Altitude   | 8-9   | int16  | meters                        |
| Satellites | 10    | uint8  | number of visible satellites  |
| Flags      | 11    | uint8  | bit 0 = GPS fix valid         |

## Architecture

```
lorawan_mapper_sup
├── lorawan_mapper_db     Postgres connection, schema, upsert_device/insert_uplink
└── lorawan_mapper_mqtt   emqtt client, subscribe, passes messages to:
        lorawan_mapper_uplink   envelope validation, codec lookup (fport_codecs),
                                 orchestration -> lorawan_mapper_db
```

`lorawan_mapper_db` and `lorawan_mapper_mqtt` monitor their external
connection themselves (monitor/`trap_exit`) and reconnect with a fixed
backoff on failure, instead of relying on supervisor restarts - a longer
DB/broker outage therefore does not lead to a crash loop of the whole
service.
