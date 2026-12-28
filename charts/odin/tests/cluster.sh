# Three rqlited, their keepers and the store of store.py, for the tests of the small data. Needs rqlited, curl, python3 and
# sha256sum. Everything lies in a new folder under /tmp, which stays for reading. Sourced by small-data.sh and faults.sh.
set -u
files=${FILES:-$(cd "$(dirname "$0")/../files" && pwd)}
tests=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d /tmp/odin-small.XXXXXX)
base=${PORTS:-14800}
mkdir -p "$T/store/b" "$T/aside"
cat "$files/lib.sh" "$files/keeper.sh" > "$T/keeper.sh"
OUT=$T RQLITE_PASSWORD=pw sh "$files/rqlite-config.sh"
printf 'user = "odin:pw"\n' > "$T/auth"
export S3_ENDPOINT="http://127.0.0.1:$base" S3_REGION=r S3_BUCKET=b S3_ACCESS_KEY=a S3_SECRET_KEY=s RQLITE_PASSWORD=pw
export RETRY_PAUSE=1 PREFIX=rqlite/tnt_test EVERY=1 KEEP_DAYS=14 EXPECT_DATA=false
store= gen=0 n1= n2= n3= k1= k2= k3= failed=0

say() { echo "== $*"; }
ok() { echo "ok: $*"; }
no() { echo "FAILED: $*"; failed=$((failed + 1)); }
# within <seconds> <command ...>: asks every second until the command succeeds.
within() { left=$1; shift; until "$@"; do left=$((left - 1)); [ "$left" -ge 0 ] || return 1; sleep 1; done; }
start_store() {
  python3 -I "$tests/store.py" "$base" "$T/store" > "$T/store.log" 2>&1 & store=$!
  within 120 curl -s -o /dev/null "$S3_ENDPOINT/" || no "the store does not start"
}
stop_store() { kill "$store" 2>/dev/null; wait "$store" 2>/dev/null; store=; }
http() { echo "127.0.0.1:$((base + $1 * 10 + 1))"; }
# start <node>: a node with an empty folder of its own, as a new pod has, and its keeper.
start() {
  gen=$((gen + 1))
  dir=${DIR:-$T/data$gen}
  eval "d$1=$dir"
  joins="127.0.0.1:$((base + 12)),127.0.0.1:$((base + 22)),127.0.0.1:$((base + 32))"
  rqlited -node-id="node$1" -http-addr="$(http "$1")" -raft-addr="127.0.0.1:$((base + $1 * 10 + 2))" -bootstrap-expect="${EXPECT:-3}" \
    -join="${JOIN:-$joins}" -auth="$T/auth.json" -join-as=odin "$dir" > "$T/node$1.$gen.log" 2>&1 &
  eval "n$1=$!"
  keeper "$1"
}
keeper() {
  SELF=$(http "$1") sh ${KFLAGS:-} "$T/keeper.sh" >> "$T/keeper$1.log" 2>&1 &
  eval "k$1=$!"
}
stop() {
  eval "p=\$n$1 q=\$k$1"
  [ -n "$p" ] && kill "$p" "$q" 2>/dev/null && wait "$p" "$q" 2>/dev/null
  eval "n$1= k$1="
}
all_up() { start 1; start 2; start 3; }
all_down() { stop 1; stop 2; stop 3; }
trap 'all_down; [ -n "$store" ] && stop_store' EXIT
ready() { SELF=$(http "$1") sh "$files/ready.sh" >/dev/null 2>&1; }
open_on_all() { ready 1 && ready 2 && ready 3; }
all_ready() { within 120 open_on_all; }
# said <pattern>: how many lines of the keepers match. more <pattern> <number>: more lines than that.
said() { cat "$T"/keeper?.log 2>/dev/null | grep -cE "$1" || :; }
more() { [ "$(said "$1")" -gt "$2" ]; }
# What a keeper says when it has looked at the store and decided.
decided='stays closed|the database is open'
# never_ready <seconds>: no node becomes ready. The time is fixed: it shows that something does not happen.
never_ready() {
  i=0
  while [ "$i" -lt "$1" ]; do
    if ready 1 || ready 2 || ready 3; then return 1; fi
    i=$((i + 1))
    sleep 1
  done
}
sql() { curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d "$1" "http://$(http 1)/db/execute" | grep -vq error || { echo "sql failed"; return 1; }; }
value() { curl -s -K "$T/auth" "http://$(http "${2:-1}")/db/query?level=strong&q=$1" | sed 's/.*"values":\[\[//; s/\]\].*//'; }
rows() { value 'SELECT%20group_concat(v)%20FROM%20t' "${1:-1}"; }
how() { value 'SELECT%20how%20FROM%20chart_gate'; }
copies() { find "$T/store/b/rqlite/tnt_test/auto" -name '*.sqlite' 2>/dev/null | sort; }
# A copy counts when its keeper has read it back and says so.
copied() {
  [ "$(copies | wc -l)" -ge "$1" ] || return 1
  last=$(copies | tail -n 1)
  [ -f "$last.sha256" ] && grep -qh "^keeper: kept .*/${last##*/}\$" "$T"/keeper?.log
}
# wait_copies <number> [seconds]
wait_copies() { within "${2:-120}" copied "$1"; }
# many <number>: at least so many copies, each with one row more. age <number>: the oldest of them are of 2020.
many() {
  while have=$(copies | wc -l) && [ "$have" -lt "$1" ]; do
    sql '["INSERT INTO t VALUES(7)"]'
    wait_copies $((have + 1)) || return 1
  done
}
age() { for f in $(copies | head -n "$1"); do touch -t 202001010000 "$f" "$f.sha256"; done; }
snapshot() { (cd "$T/store" && find . -type f ! -name alive -exec sha256sum {} + | sort); }

