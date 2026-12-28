#!/bin/sh
# The small data on a volume: one rqlited that keeps its folder, a copy only now and then, and the store of store.py:
#   charts/odin/tests/disk.sh
# Needs rqlited, curl, python3 and sha256sum. Everything lies in a new folder under /tmp, which stays for reading.
set -u
PORTS=${PORTS:-15800}
. "$(dirname "$0")/cluster.sh"
export EVERY=3600 SOON=2
# The node as the chart starts it with rqlite.nodes: 1, always with the same folder.
up() {
  rqlited -node-id=node1 -http-addr="$(http 1)" -raft-addr="127.0.0.1:$((base + 12))" -auth="$T/auth.json" "$T/disk" >> "$T/node1.log" 2>&1 & n1=$!
  mkdir -p "$T/work"
  WORK=$T/work SELF=$(http 1) sh "$T/keeper.sh" >> "$T/keeper1.log" 2>&1 & k1=$!
}
# As the two probes of the pod: rqlite knows its leader, and the database is open.
open_and_led() { curl -sf "http://$(http 1)/readyz" > /dev/null && ready 1; }
wait_ready() { within 120 open_and_led; }

start_store
up
if wait_ready && [ "$(how)" = '"a new installation"' ]; then ok "a new installation on one node"; else no "first start"; fi
sql '["CREATE TABLE odin_schema_migration(number)","CREATE TABLE t(v)","INSERT INTO t VALUES(1)"]'
if wait_copies 1; then ok "the first copy comes soon after the tables, not after an hour"; else no "no first copy"; fi
sql '["INSERT INTO t VALUES(2)"]'
# A fixed time: it shows that no copy comes.
sleep 6
[ "$(copies | wc -l)" -eq 1 ] && ok "then no copy before its time" || no "a copy too early"

stop_store; stop 1
failures=$(said 'no copy is made')
up
if wait_ready && [ "$(rows)" = '"1,2"' ]; then ok "a restart without the store: everything is there, also what no copy has"; else no "restart: $(rows)"; fi
within 120 more 'no copy is made' "$failures" || no "no copy failed"
start_store
if wait_copies 2; then ok "the store comes back: the copy that failed is made soon"; else no "a failed copy waits for the next day"; fi

cp "$(copies | head -n 1)" "$T/aside/backup"
if WORK=$T/work SELF=$(http 1) RESTORE_WAIT=120 sh "$T/keeper.sh" restore "$T/aside/backup" > "$T/restore.log" 2>&1 && [ "$(rows)" = '"1"' ]; then
  ok "restore wakes the keeper"; else no "restore: $(tail -n 1 "$T/restore.log")"; fi

stop 1
rm -rf "$T/disk"
made=$(said '^keeper: kept ')
up
if wait_ready && [ "$(rows)" = '"1"' ]; then ok "a lost volume: the newest copy is loaded"; else no "lost volume: $(rows)"; fi
# The keeper copies what it has loaded by itself: only a copy after that one answers a person.
within 120 more '^keeper: kept ' "$made" || no "no copy after the load"

n=$(copies | wc -l)
sql '["INSERT INTO t VALUES(8)"]'
touch "$T/work/wake"
if wait_copies $((n + 1)); then ok "a copy when a person asks for one"; else no "no copy by hand"; fi

# The first round of the keeper must end well before the hour, or the hour is set again, further ahead.
for ahead in 120 600; do
  stop 1
  rm -f "$T/store/b/rqlite/tnt_test/alive"
  hour=$(($(date -u +%s) + ahead))
  export AT=$((hour % 86400))
  up
  wait_ready || no "not ready before the hour"
  # Once the first round has ended the keeper waits for the hour.
  within 120 test -f "$T/store/b/rqlite/tnt_test/alive" || no "the first round did not end"
  [ $((hour - $(date -u +%s))) -lt 30 ] || break
done
n=$(copies | wc -l)
sql '["INSERT INTO t VALUES(9)"]'
# A fixed time: it shows that no copy comes.
sleep 5
[ "$(copies | wc -l)" -eq "$n" ] && ok "no copy before the hour" || no "a copy before its hour"
if wait_copies $((n + 1)) $((ahead + 180)); then ok "the copy of the day is made at its hour"; else no "no copy at its hour"; fi

# Not killed by the signal, which would be 143: as the first process of a container it would live on.
began=$(date +%s)
kill -TERM "$k1"; wait "$k1"; code=$?
if [ "$code" = 0 ] && [ $(($(date +%s) - began)) -le 30 ]; then ok "a stop ends the keeper"; else no "a stop: code $code"; fi

echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
