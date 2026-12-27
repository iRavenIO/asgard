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
wait_ready() { i=0; until curl -sf "http://$(http 1)/readyz" > /dev/null && ready 1; do i=$((i + 1)); [ "$i" -gt "${1:-30}" ] && return 1; sleep 1; done; }
kept() { i=0; until [ "$(copies | wc -l)" -ge "$1" ]; do i=$((i + 1)); [ "$i" -gt "${2:-15}" ] && return 1; sleep 1; done; }

start_store
up
if wait_ready && [ "$(how)" = '"a new installation"' ]; then ok "a new installation on one node"; else no "first start"; fi
sql '["CREATE TABLE odin_schema_migration(number)","CREATE TABLE t(v)","INSERT INTO t VALUES(1)"]'
if kept 1; then ok "the first copy comes soon after the tables, not after an hour"; else no "no first copy"; fi
sleep 3
sql '["INSERT INTO t VALUES(2)"]'
sleep 6
[ "$(copies | wc -l)" -eq 1 ] && ok "then no copy before its time" || no "a copy too early"

stop_store; stop 1
up
if wait_ready && [ "$(rows)" = '"1,2"' ]; then ok "a restart without the store: everything is there, also what no copy has"; else no "restart: $(rows)"; fi
sleep 5
start_store
if kept 2; then ok "the store comes back: the copy that failed is made soon"; else no "a failed copy waits for the next day"; fi
sleep 3

cp "$(copies | head -n 1)" "$T/aside/backup"
if WORK=$T/work SELF=$(http 1) RESTORE_WAIT=30 sh "$T/keeper.sh" restore "$T/aside/backup" > "$T/restore.log" 2>&1 && [ "$(rows)" = '"1"' ]; then
  ok "restore wakes the keeper"; else no "restore: $(tail -n 1 "$T/restore.log")"; fi

stop 1
rm -rf "$T/disk"
up
if wait_ready && [ "$(rows)" = '"1"' ]; then ok "a lost volume: the newest copy is loaded"; else no "lost volume: $(rows)"; fi

n=$(copies | wc -l)
sql '["INSERT INTO t VALUES(8)"]'
touch "$T/work/wake"
if kept $((n + 1)) 40; then ok "a copy when a person asks for one"; else no "no copy by hand"; fi

stop 1
rm -f "$T/store/b/rqlite/tnt_test/alive"
export AT=$((($(date -u +%s) + 45) % 86400))
up
wait_ready || no "not ready before the hour"
# The first round of the keeper has ended: from now on it waits for the hour.
i=0; until [ -f "$T/store/b/rqlite/tnt_test/alive" ] || [ "$i" -gt 30 ]; do i=$((i + 1)); sleep 1; done
n=$(copies | wc -l)
sql '["INSERT INTO t VALUES(9)"]'
sleep 5
[ "$(copies | wc -l)" -eq "$n" ] && ok "no copy before the hour" || no "a copy before its hour"
if kept $((n + 1)) 60; then ok "the copy of the day is made at its hour"; else no "no copy at its hour"; fi

# Not killed by the signal, which would be 143: as the first process of a container it would live on.
began=$(date +%s)
kill -TERM "$k1"; wait "$k1"; code=$?
if [ "$code" = 0 ] && [ $(($(date +%s) - began)) -le 2 ]; then ok "a stop ends the keeper at once"; else no "a stop: code $code"; fi

echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
