# Grafana dashboard

The lorawan_mapper service writes exclusively to Postgres. Grafana is run
directly as a Postgres data source, there is no dedicated API.

## 1. Create the data source

Grafana → Connections → Data sources → Add data source → **PostgreSQL**

- Host: `<host>:5432`
- Database: `lorawan_mapper`
- User/Password: as configured in `config/sys.config` under `postgres`
  (a dedicated read-only DB user is recommended, see below)
- TLS/SSL Mode: depending on the Postgres setup
- Version: matching the Postgres version in use

Recommended: a dedicated, read-only database user for Grafana:

```sql
CREATE ROLE grafana_reader LOGIN PASSWORD '...';
GRANT CONNECT ON DATABASE lorawan_mapper TO grafana_reader;
GRANT USAGE ON SCHEMA public TO grafana_reader;
GRANT SELECT ON devices, uplinks, gateway_receptions, latest_positions, gateway_coverage TO grafana_reader;
```

## 2. Import the dashboard

Grafana → Dashboards → New → Import → upload `dashboard.json` → assign the
data source created in step 1 in the "Postgres" selection field.

## 3. Panels

- **Device positions (current)** - Geomap on the `latest_positions` view
  (only uplinks with a valid GPS fix, last known position per device).
- **Signal strength per device** - time series of `best_rssi`/`best_snr`
  from `uplinks` (liveness and reception-quality tracking, even without a
  valid GPS fix).
- **Gateway coverage** - Geomap on the `gateway_coverage` view, with a
  dashboard variable `gateway_id` to filter on one or more gateways. Shows
  at which device positions a gateway actually received uplinks, colored
  by RSSI - useful for assessing real-world radio coverage per gateway.

All queries access the tables/views defined in `priv/sql/001_schema.sql`
directly - for your own extensions (further device/payload types),
additional panels with custom SQL can be added.
