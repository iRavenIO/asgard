#!/bin/sh
# What clickhouse.sh says to the server about the user for Grafana, with a curl that only writes it down.
set -u
chart=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/odin-lock.XXXXXX)
mkdir -p "$T/bin" "$T/admin" "$T/installations/north" "$T/installations/south"
echo pw > "$T/admin/trace-store-password"
echo a > "$T/installations/north/trace-store-password"
echo b > "$T/installations/south/trace-store-password"
cat > "$T/bin/curl" <<'END'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
statement=$(cat)
echo "$statement" >> "$SAID"
case $statement in 'SELECT 1') echo 1 > "$out" ;; *) : > "$out" ;; esac
printf 200
END
chmod +x "$T/bin/curl"
sed -e "s|/admin/|$T/admin/|g" -e "s|/installations/|$T/installations/|g" "$chart/files/clickhouse.sh" > "$T/clickhouse.sh"
SAID="$T/said" PATH="$T/bin:$PATH" ENDPOINT=x ADMIN_USER=default INSTALLATIONS="north south" GRAFANA=south sh "$T/clickhouse.sh" > "$T/log" 2>&1
status=$?
failed=0
want() { grep -qxF "$1" "$T/said" && echo "ok: $1" || { echo "FAILED: $1"; failed=1; }; }
[ "$status" = 0 ] || { echo "FAILED: status $status, $(cat "$T/log")"; failed=1; }
want 'CREATE USER IF NOT EXISTS north_odin_grafana IDENTIFIED WITH no_authentication HOST NONE'
want 'ALTER USER north_odin_grafana HOST NONE'
want 'ALTER USER south_odin_grafana HOST ANY'
exit $failed
