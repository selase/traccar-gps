#!/usr/bin/env bash
set -euo pipefail

# Deletes Traccar positions and events older than 7 days while keeping
# each device's latest position referenced by tc_devices.positionid.
cd "$(dirname "$0")"

docker compose exec -T traccar-db psql -U traccar -d traccar -v ON_ERROR_STOP=1 <<'SQL'
DELETE FROM tc_positions
WHERE servertime < NOW() - INTERVAL '7 days'
  AND id NOT IN (SELECT positionid FROM tc_devices WHERE positionid IS NOT NULL);

DELETE FROM tc_events
WHERE eventtime < NOW() - INTERVAL '7 days';
SQL
