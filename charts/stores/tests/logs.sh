#!/bin/sh
# Every log that the trace store keeps about itself has a bound in days, at a real server with the configuration of the chart.
# Needs helm, and docker or podman (ENGINE), and the image of values.yaml. It makes one container and removes it.
set -eu
chart=$(cd "$(dirname "$0")/.." && pwd)
engine=${ENGINE:-docker}
image=$(sed -n 's|^  image: \(.*clickhouse-server:.*\)$|\1|p' "$chart/values.yaml")
name=odin-logs-$$
T=$(mktemp -d /tmp/odin-logs.XXXXXX)
trap '"$engine" rm -f "$name" > /dev/null 2>&1 || true; rm -rf "${T:?}"' EXIT
trap 'exit 1' INT TERM
helm template s "$chart" --set clickhouse.logDays=3 -s templates/clickhouse.yaml |
  sed -n '/^  server.xml: |/,/^  users.xml: |/p' | sed '1d;$d;s/^    //' > "$T/server.xml"
"$engine" create --name "$name" --memory 1g --user 101:101 --entrypoint clickhouse-server "$image" --config-file=/etc/clickhouse-server/config.xml > /dev/null
"$engine" cp "$T/server.xml" "$name:/etc/clickhouse-server/config.d/odin.xml" > /dev/null
"$engine" start "$name" > /dev/null
ask() { "$engine" exec "$name" clickhouse-client -q "$1"; }
tries=0
until ask 'SELECT 1' > /dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -gt 60 ] || [ "$("$engine" inspect -f '{{.State.Running}}' "$name")" != true ]; then
    echo "the trace store did not start:"; "$engine" logs "$name" 2>&1 | grep -iE "exception|error" | head -n 5; exit 1
  fi
  sleep 1
done
ask "SELECT 1 SETTINGS opentelemetry_start_trace_probability = 1" > /dev/null
ask 'SYSTEM FLUSH LOGS'
logs="FROM system.tables WHERE database = 'system' AND engine LIKE '%MergeTree'"
all=$(ask "SELECT count() $logs")
echo "logs: $(ask "SELECT arrayStringConcat(groupArray(name), ' ') $logs")"
[ "$all" -ge 5 ] || { echo "FAILED: only $all logs are there, so this shows nothing"; exit 1; }
without=$(ask "SELECT name $logs AND engine_full NOT LIKE '%TTL%toIntervalDay(3)%'")
if [ -n "$without" ]; then echo "FAILED: without the bound: $without"; exit 1; fi
echo "ok: all $all logs are kept for 3 days"
