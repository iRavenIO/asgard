#!/bin/sh
# What an installation may read of system.mutations, at a real server with two installations made by clickhouse.sh.
# Saga asks there whether a removal is done. The text of a mutation holds ids of people, so nobody may see those of another.
# Needs docker or podman (ENGINE), and the image of values.yaml. It makes one container and removes it.
set -eu
chart=$(cd "$(dirname "$0")/.." && pwd)
engine=${ENGINE:-docker}
image=$(sed -n 's|^  image: \(.*clickhouse-server:.*\)$|\1|p' "$chart/values.yaml")
name=odin-mutations-$$
T=$(mktemp -d /tmp/odin-mutations.XXXXXX)
trap '"$engine" rm -f "$name" > /dev/null 2>&1 || true; rm -rf "${T:?}"' EXIT
trap 'exit 1' INT TERM
mkdir -p "$T/admin" "$T/installations/north" "$T/installations/south"
for f in admin installations/north installations/south; do od -An -N16 -tx1 /dev/urandom | tr -d ' \n' > "$T/$f/trace-store-password"; done
# As the chart starts it: the image's own config.xml, which asks for a right on each system table.
"$engine" run -d --name "$name" --memory 1g -p 127.0.0.1::8123 -e ADMIN_HASH="$(sha256sum < "$T/admin/trace-store-password" | cut -d ' ' -f 1)" \
  --entrypoint sh "$image" -c 'cat > /etc/clickhouse-server/users.d/odin.xml <<X
<clickhouse><users><default><password remove="1"/><password_sha256_hex from_env="ADMIN_HASH"/><networks replace="replace"><ip>::/0</ip></networks><access_management>1</access_management></default></users></clickhouse>
X
echo "<clickhouse><listen_host>0.0.0.0</listen_host></clickhouse>" > /etc/clickhouse-server/config.d/odin.xml
chown -R 0 /var/lib/clickhouse # it runs as the owner of its data
exec clickhouse-server --config-file=/etc/clickhouse-server/config.xml' > /dev/null
at=http://$("$engine" port "$name" 8123 | head -n 1)
tries=0
until [ "$(curl -s --max-time 2 "$at/ping")" = Ok. ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 60 ] || [ "$("$engine" inspect -f '{{.State.Running}}' "$name")" != true ]; then
    echo "the trace store did not start:"; "$engine" logs "$name" 2>&1 | tail -n 5; exit 1
  fi
  sleep 1
done
sed -e "s|/admin/|$T/admin/|g" -e "s|/installations/|$T/installations/|g" "$chart/files/clickhouse.sh" > "$T/clickhouse.sh"
rights() { ENDPOINT=$at ADMIN_USER=default INSTALLATIONS="$1" GRAFANA='' sh "$T/clickhouse.sh"; }
as() { # as <user> <statement>
  if [ "$1" = default ]; then file=$T/admin; else file=$T/installations/$1; fi
  printf 'X-ClickHouse-User: %s\nX-ClickHouse-Key: %s\n' "$1" "$(cat "$file/trace-store-password")" > "$T/auth"
  printf '%s' "$2" | curl -s --max-time 30 -H "@$T/auth" --data-binary @- "$at/?mutations_sync=1"
}
failed=0
is() { # is <what> <wanted> <got>
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAILED: $1: wanted [$2], got [$(echo "$3" | cut -c1-200)]"; failed=1; fi
}
refused() { is "$1" 'Code: 497' "$(as "$2" "$3" | grep -oE '^Code: [0-9]+' || true)"; }

rights 'north south'
# An installation made before the right was given gets it when the job runs again.
as default 'REVOKE SELECT ON system.mutations FROM north, south'
refused 'without the right it is refused, so this server is set as in the chart' north 'SELECT mutation_id FROM system.mutations'
rights 'north south' > /dev/null
for n in north south; do
  as "$n" "CREATE TABLE ${n}_saga.span (user String) ENGINE = MergeTree ORDER BY tuple()"
  as "$n" "INSERT INTO ${n}_saga.span VALUES ('of-$n')"
  as "$n" "ALTER TABLE ${n}_saga.span DELETE WHERE user = 'of-$n'"
done
is 'the server holds a mutation of each' 2 "$(as default "SELECT count() FROM system.mutations WHERE database IN ('north_saga', 'south_saga')")"
for n in north south; do
  is "$n sees its own mutation, and no other" "${n}_saga" "$(as "$n" 'SELECT database FROM system.mutations')"
  is "$n reads what Saga asks for" 1 "$(as "$n" "SELECT count() FROM (SELECT mutation_id, command, latest_fail_reason FROM system.mutations WHERE database = '${n}_saga' AND table = 'span' AND is_done = 1 AND position(command, 'of-$n') > 0)")"
done
is 'north cannot find the ids of south' 0 "$(as north "SELECT count() FROM system.mutations WHERE position(command, 'of-south') > 0 OR database = 'south_saga'")"
refused 'the other columns stay closed' north 'SELECT parts_to_do FROM system.mutations'
refused 'the right cannot be passed on' north 'GRANT SELECT(command) ON system.mutations TO south'
refused 'other tables of the system stay closed' north 'SELECT name FROM system.users'
exit $failed
