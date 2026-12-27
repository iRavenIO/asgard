# Keeps the small data of an installation: it loads the newest whole copy into an empty or an outdated rqlite, and it keeps
# copies of an open one. Only the node that leads does anything.
#
# The table chart_gate has one row: open (1: the programs may use the database) and copy, a number that only grows. The number
# is raised through raft before each copy and is the name of the copy; no clock of a node decides which copy is the newest. A
# leader that sees a copy with a greater number than its database closes the gate and loads that copy.
#
# Needs: what lib.sh needs, PREFIX (the folder of this installation in the bucket), RQLITE_PASSWORD, EVERY (seconds between
# copies), KEEP_DAYS, EXPECT_DATA (true: an empty database is never a new installation). SELF is the node, ROUNDS ends the
# loop after so many rounds, RETRY_PAUSE and SOON shorten the waits (tests). PASS_OVER is the greatest number of a copy that may be
# passed over although the store cannot give it or rqlite refuses it: the word of the operator, because going back loses rows.
#
#   keeper.sh restore <key in the bucket, a file, or - for standard input>
# makes that backup the newest copy and waits until the database is loaded from it. Nobody else loads anything into rqlite.
set -u
SELF=${SELF:-127.0.0.1:4001}
PASS_OVER=${PASS_OVER:-0}
# What an earlier start of this container left behind takes room.
if [ "${1:-}" = restore ]; then
  # Beside the running keeper: a folder of its own.
  work=$work/restore
  mkdir -p "$work"
  printf 'user = "%s:%s"\n' "$S3_ACCESS_KEY" "$S3_SECRET_KEY" > "$work/s3"
fi
rm -f "$work/db" "$work/copy" "$work/sum" "$work/page" "$work/answer" "$work/keys" "$work/times" "$work/why" "$work/refused"
printf 'user = "odin:%s"\n' "$RQLITE_PASSWORD" > "$work/rqlite"

say() { echo "keeper: $*"; }
rq() { curl -sSf --max-time 600 -K "$work/rqlite" "$@"; }
query() { rq --get --data-urlencode "q=$2" "http://$SELF/db/query?level=$1"; }
# The one number a statement answers; fails when there is no answer.
number() {
  out=$(query strong "$1") || return 1
  out=$(printf %s "$out" | sed -n 's/.*"values":\[\[\([0-9][0-9]*\)\]\].*/\1/p')
  [ -n "$out" ] && echo "$out"
}
leads() { [ "$(rq "http://$SELF/status?key=store.raft.state" 2>/dev/null | tr -d '"\n ')" = Leader ]; }
# Sets state (none, open or closed) and mine, the number of the database. Fails when rqlite does not say.
gate() {
  state=none mine=0
  n=$(number "SELECT count(*) FROM sqlite_master WHERE name='chart_gate'") || return 1
  [ "$n" = 1 ] || return 0
  out=$(query strong "SELECT open, copy FROM chart_gate") || return 1
  case $out in *'"values":'*) ;; *'"error"'*) return 1 ;; *) return 0 ;; esac
  out=$(printf %s "$out" | sed -n 's/.*"values":\[\[\([01]\),\([0-9][0-9]*\)\]\].*/\1 \2/p')
  [ -n "$out" ] || return 1
  mine=${out#* }
  if [ "${out% *}" = 1 ]; then state=open; else state=closed; fi
}
# change <statement>: 0 when it changed exactly one row. A node that does not lead is answered and nothing is passed on.
change() {
  answer=$(rq -H 'Content-Type: application/json' -d "$1" "http://$SELF/db/execute?redirect") || return 1
  case $answer in *'"error"'*) say "rqlite refuses: $answer"; return 1 ;; esac
  case $answer in *'"rows_affected":1}'* | *'"rows_affected":1,'*) return 0 ;; esac
  return 1
}
make_table() {
  answer=$(rq -H 'Content-Type: application/json' -d '["CREATE TABLE IF NOT EXISTS chart_gate (id INTEGER PRIMARY KEY, how TEXT NOT NULL, open INTEGER NOT NULL, copy INTEGER NOT NULL)"]' "http://$SELF/db/execute?redirect") || return 1
  case $answer in *'"error"'*) say "rqlite refuses: $answer"; return 1 ;; esac
}
# Every write of the gate is one statement that changes the row only while it is still what this keeper has read, and no
# write lowers the number. When nothing changes, another has been at work: the next round reads again.
first_row() { # <number> <why>, only where there is no row yet
  make_table && change "$(printf '[["INSERT OR IGNORE INTO chart_gate VALUES (1, ?, 1, %s)","%s"]]' "$1" "$2")" || return 1
  say "the database is open: $2"
}
set_gate() { # <open> <number> <why>, on the row as read into state and mine
  was_open=0
  [ "$state" = open ] && was_open=1
  change "$(printf '[["UPDATE chart_gate SET open = %s, copy = max(copy, %s), how = ? WHERE id = 1 AND open = %s AND copy = %s","%s"]]' "$1" "$2" "$was_open" "$mine" "$3")" || return 1
  if [ "$1" = 1 ]; then state=open; say "the database is open: $3"; else state=closed; say "THE DATABASE IS CLOSED: $3"; fi
}
# Why the database stays closed: in the log, and for the probe that says why the pod is not ready.
closed_because() { say "$*"; echo "$*" > "$work/why"; }

# Every object under $PREFIX/: its key into $work/keys, key and time into $work/times. Fails unless the store answers with a
# whole list: a missing bucket is not an empty one, and neither is a page of something between.
list() {
  : > "$work/times"
  after=
  while :; do
    status=$(s3 "?list-type=2&prefix=$(printf %s "$PREFIX/" | sed 's|/|%2F|g')$after" -o "$work/page")
    [ "$status" = 200 ] || return 1
    grep -q '<ListBucketResult' "$work/page" && grep -q '</ListBucketResult>' "$work/page" || { status="200 without a list"; return 1; }
    awk 'BEGIN { RS = "<" }
      /^Key>/ { key = substr($0, 5) }
      /^LastModified>/ { at = substr($0, 14, 19) }
      /^\/Contents>/ { print key, at; key = at = "" }' "$work/page" >> "$work/times"
    grep -q '<IsTruncated>true' "$work/page" || break
    after="&start-after=$(tail -n 1 "$work/times" | cut -d ' ' -f 1 | sed 's|/|%2F|g')"
  done
  cut -d ' ' -f 1 "$work/times" > "$work/keys"
}
copies() { grep "^$PREFIX/auto/[0-9]*\.sqlite\$" "$work/keys" | sort -r; }
has() { grep -qxF "$1" "$work/keys"; }
# The number in the name of a copy, without its leading zeros.
of() { n=${1##*/} n=${n%.sqlite}; n=${n#"${n%%[!0]*}"}; echo "${n:-0}"; }
top() { key=$(copies | head -n 1); if [ -n "$key" ]; then of "$key"; else echo 0; fi; }
# A SQLite file is as long as its header says.
whole() {
  [ "$(head -c 15 "$1")" = "SQLite format 3" ] || return 1
  file=$1
  # shellcheck disable=SC2046
  set -- $(od -An -tu1 -j16 -N2 "$file") $(od -An -tu1 -j28 -N4 "$file")
  page=$(($1 * 256 + $2))
  if [ "$page" = 1 ]; then page=65536; fi
  [ "$(($(wc -c < "$file")))" = "$((page * ($3 * 16777216 + $4 * 65536 + $5 * 256 + $6)))" ]
}

# fetch <key>: the object into $work/copy, its checksum as it should be into $want. 0: they agree; 1: they differ three
# times; 2: the store does not give it.
fetch() {
  for try in 1 2 3; do
    status=$(s3 "$1.sha256" -o "$work/sum")
    [ "$status" = 200 ] || return 2
    want=$(cut -c1-64 < "$work/sum")
    status=$(s3 "$1" -o "$work/copy")
    [ "$status" = 200 ] || return 2
    [ "$(sha256sum < "$work/copy" | cut -c1-64)" = "$want" ] && return 0
    say "$1: the checksum is wrong, try $try"
    sleep "${RETRY_PAUSE:-5}"
  done
  return 1
}

# load <key>: 0 loaded, 1 the copy is half or broken, 2 the store does not give it or rqlite refuses it, 3 not now. Only a
# whole copy is given to rqlite, and only by the node that leads a database that is still empty or closed, as it was when
# this round read it. rqlite decides the first itself: with "redirect" a node that does not lead answers with another address
# and passes nothing on.
load() {
  if ! has "$1.sha256"; then say "passed over $1: it has no checksum, so its upload did not end"; return 1; fi
  fetch "$1"
  case $? in
    1) say "passed over $1: its checksum is wrong"; return 1 ;;
    2) say "$1: the store answers $status"; return 2 ;;
  esac
  if ! whole "$work/copy"; then say "passed over $1: it is not a whole database"; return 1; fi
  # The download took time: ask again, directly before the load.
  was_state=$state was_mine=$mine
  gate || return 3
  if [ "$state" != "$was_state" ] || [ "$mine" != "$was_mine" ] || ! leads; then say "$1: not loaded, another has been at work"; return 3; fi
  code=$(curl -s -o "$work/answer" -w '%{http_code}' --max-time 600 -K "$work/rqlite" -H 'Content-Type: application/octet-stream' \
    -X POST -T "$work/copy" "http://$SELF/db/load?redirect") || code=000
  case $code in 301 | 000) say "$1: not loaded, status $code"; return 3 ;; esac
  if [ "$code" != 200 ] || grep -q '"error"' "$work/answer"; then say "$1: rqlite refuses it, status $code"; return 2; fi
  n=$(number "SELECT count(*) FROM sqlite_master WHERE type='table'") || return 3
  [ "$n" != 0 ] || { say "passed over $1: it holds no table"; return 1; }
}

# refused <key>: counts the rounds in which a copy could not be given or was refused.
refused() { echo "$1" >> "$work/refused"; grep -cxF "$1" "$work/refused"; }

# after_load <number> <why>: the row now is the loaded one, or there is none. It is opened with the greatest number.
after_load() {
  make_table || return 1
  change "$(printf '[["INSERT OR IGNORE INTO chart_gate VALUES (1, ?, 0, 0)","%s"]]' "$2")" || :
  gate || return 1
  set_gate 1 "$1" "$2"
}

# Decides what a database becomes that is empty, or closed because a copy is ahead of it.
settle() {
  if [ "$state" = none ]; then
    n=$(number "SELECT count(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name != 'chart_gate'") || return
    # Number 0: a copy, if there is one, is ahead of it.
    if [ "$n" != 0 ]; then first_row 0 "the database already holds data"; return; fi
  fi
  if ! list; then closed_because "the object store answers $status; the database stays closed"; return; fi
  was=$state had=$mine highest=$(top) passed=
  for key in $(copies); do
    number_of=$(of "$key")
    if [ "$was" = closed ] && [ "$number_of" -le "$had" ]; then break; fi
    load "$key"
    case $? in
      0) after_load "$highest" "loaded $key${passed:+, passed over$passed}"; return ;;
      1) passed="$passed $key" ;;
      2)
        times=$(refused "$key")
        if [ "$times" -lt 3 ]; then closed_because "trying $key again; the database stays closed"; return; fi
        if [ "$number_of" -gt "$PASS_OVER" ]; then
          closed_because "$key cannot be loaded ($times tries); the database stays closed. Going back to an older copy loses what was written after it: set rqlite.passOver to $number_of, or use restore"
          return
        fi
        passed="$passed $key"
        ;;
      *) return ;;
    esac
  done
  if [ "$was" = closed ]; then
    if [ "$highest" -le "$PASS_OVER" ]; then set_gate 1 "$highest" "kept its own data, as rqlite.passOver allows:$passed"; return; fi
    closed_because "no copy ahead of this database can be loaded:$passed; it stays closed. To keep its own data set rqlite.passOver to $highest, or use restore"
    return
  fi
  if [ -n "$passed" ] || has "$PREFIX/expected" || grep -q "^$PREFIX/auto/" "$work/keys" || [ "$EXPECT_DATA" = true ]; then
    closed_because "no whole copy, although one is expected; the database stays closed. See the README of the chart: Loading a backup"
    return
  fi
  first_row 0 "a new installation"
}

# The time of the store, never of a node.
epoch() { date -u -d "$(echo "$1" | tr T ' ')" +%s 2>/dev/null || date -u -j -f '%Y-%m-%dT%H:%M:%S' "$1" +%s; }
stamp() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%S; }
drop() {
  for k in "$1.sha256" "$1"; do
    status=$(s3 "$k" -o /dev/null -X DELETE)
    case $status in 200 | 204 | 404) ;; *) say "cannot remove $k: $status" ;; esac
  done
}
# All copies of the last hour, one an hour for two days, one a day for KEEP_DAYS. The five newest whole ones always stay.
thin() {
  latest=$(cut -d ' ' -f 2 "$work/times" | sort | tail -n 1)
  [ -n "$latest" ] || return 0
  now=$(epoch "$latest")
  hour_ago=$(stamp $((now - 3600)))
  two_days=$(stamp $((now - 172800)))
  oldest=$(stamp $((now - KEEP_DAYS * 86400)))
  count=0 last_hour= last_day=
  for key in $(copies); do
    at=$(grep -F "$key " "$work/times" | head -n 1 | cut -d ' ' -f 2)
    if ! has "$key.sha256"; then
      if [ "$at" \< "$oldest" ]; then drop "$key"; fi
      continue
    fi
    count=$((count + 1))
    hour=${at%??????} day=${at%T*}
    if [ "$count" -le 5 ] || [ "$at" \> "$hour_ago" ] || { [ "$at" \> "$two_days" ] && [ "$hour" != "$last_hour" ]; } ||
      { [ "$at" \> "$oldest" ] && [ "$day" != "$last_day" ]; }; then
      last_hour=$hour last_day=$day
    else
      drop "$key"
    fi
  done
}

# copy: a new copy of the database, when it differs from the newest whole one. Fails when the data is not all in a copy.
copy() {
  # Data without the tables of a product is never a copy.
  n=$(number "SELECT count(*) FROM sqlite_master WHERE name LIKE '%_schema_migration'") || return 1
  [ "$n" != 0 ] || { nothing=yes; return 0; }
  rq -o "$work/db" "http://$SELF/db/backup" || { say "rqlite gives no copy"; return 1; }
  last=
  for key in $(copies); do
    has "$key.sha256" || continue
    if [ "$(s3 "$key.sha256" -o "$work/sum")" = 200 ]; then last=$(cut -c1-64 < "$work/sum"); fi
    break
  done
  [ "$(sha256sum < "$work/db" | cut -c1-64)" != "$last" ] || return 0
  answer=$(query none "PRAGMA integrity_check") || return 1
  case $answer in *'[["ok"]]'*) ;; *) say "the data is not whole; no copy is made: $answer"; return 1 ;; esac
  # The number is raised through raft: only a node that the others follow gets this far.
  next=$((mine + 1))
  change "[\"UPDATE chart_gate SET copy = copy + 1 WHERE id = 1 AND open = 1 AND copy = $mine\"]" || return 1
  gate || return 1
  if [ "$state" != open ] || [ "$mine" != "$next" ] || [ "$mine" -le "$(top)" ]; then say "no copy: another has been at work"; return 1; fi
  rq -o "$work/db" "http://$SELF/db/backup" || { say "rqlite gives no copy"; return 1; }
  whole "$work/db" || { say "the copy of rqlite is not whole; it is not kept"; return 1; }
  sum=$(sha256sum < "$work/db" | cut -c1-64)
  key="$PREFIX/auto/$(printf %012d "$mine").sqlite"
  echo "$sum $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$work/sum"
  # The checksum comes after the data: a copy without one did not end.
  if ! { put "$key" "$work/db" && put "$key.sha256" "$work/sum"; }; then
    say "the object store answers $status; the copy is not kept"
    return 1
  fi
  rm -f "$work/db"
  # Read back: a copy counts only as the store gives it again.
  if ! fetch "$key"; then
    say "$key does not come back as it was written; it does not count"
    status=$(s3 "$key.sha256" -o /dev/null -X DELETE)
    return 1
  fi
  put "$PREFIX/expected" "$work/sum" || { say "the object store answers $status"; return 1; }
  say "kept $key"
  printf '%s\n%s.sha256\n' "$key" "$key" >> "$work/keys"
}

# One round of an open database. kept is yes when all data is in a copy: otherwise the next round comes soon.
keep() {
  kept= nothing=
  if ! list; then say "the object store answers $status; no copy is made"; return; fi
  gate || return
  [ "$state" = open ] || return
  if [ "$(top)" -gt "$mine" ]; then
    set_gate 0 "$mine" "the store holds copy $(top), ahead of this database at $mine; it was behind or cut off" || :
    return
  fi
  if copy; then
    date -u +%s > "$work/alive"
    if put "$PREFIX/alive" "$work/alive"; then [ -n "$nothing" ] || kept=yes; else say "the object store answers $status"; fi
  fi
  # Also when no copy could be stored: a full bucket must get room again.
  thin
}

# restore <key, file or ->: the backup becomes the newest copy, far enough above every other that no copy made meanwhile
# reaches it; the keeper of the node that leads closes the database and loads it.
restore() {
  case $1 in
    -) cat > "$work/copy" ;;
    *)
      if [ -f "$1" ]; then cp "$1" "$work/copy"
      else
        status=$(s3 "$1" -o "$work/copy")
        [ "$status" = 200 ] || { say "restore: $1 is no file, and the store answers $status for it"; return 1; }
      fi ;;
  esac
  whole "$work/copy" || { say "restore: $1 is not a whole database"; return 1; }
  list || { say "restore: the object store answers $status"; return 1; }
  gate || { say "restore: rqlite does not answer"; return 1; }
  number_new=$(top)
  [ "$mine" -le "$number_new" ] || number_new=$mine
  number_new=$((number_new + 1000))
  key="$PREFIX/auto/$(printf %012d "$number_new").sqlite"
  echo "$(sha256sum < "$work/copy" | cut -c1-64) $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$work/sum"
  # The checksum first: the copy is whole from the moment it is there.
  { put "$key.sha256" "$work/sum" && put "$key" "$work/copy"; } || { say "restore: the object store answers $status"; return 1; }
  rm -f "$work/copy"
  : > "$work/../wake"
  say "restore: $1 is $key now; waiting until it is loaded"
  waited=0
  while [ "$waited" -lt "${RESTORE_WAIT:-900}" ]; do
    if gate && [ "$state" = open ] && [ "$mine" -ge "$number_new" ] &&
      [ "$(number "SELECT count(*) FROM chart_gate WHERE how LIKE 'loaded $key%'")" = 1 ]; then
      say "restore: the database is loaded from $1"
      return 0
    fi
    sleep 3
    waited=$((waited + 3))
  done
  say "restore: not loaded after $waited seconds; the log of the keeper of the node that leads says why"
  return 1
}
if [ "${1:-}" = restore ]; then
  [ -n "${2:-}" ] || { say "restore needs a key, a file or -"; exit 2; }
  restore "$2"
  exit
fi

# rest <seconds>, or less: `restore` in this pod asks for a round at once.
rest() {
  left=$1
  while [ "$left" -gt 0 ] && [ ! -f "$work/wake" ]; do
    step=$((left < 5 ? left : 5))
    # In the background, so that a stop ends the wait at once.
    sleep "$step" &
    wait $!
    left=$((left - step))
  done
  rm -f "$work/wake"
}

# until_at: the seconds until AT, the time of the daily copy in seconds after midnight, UTC; a whole day when it is now.
until_at() { echo $(((AT - $(date -u +%s) % 86400 + 86399) % 86400 + 1)); }

# The first process of a container ignores a stop that it does not take itself, and the pod, with its rqlite, would be away for the
# whole time that Kubernetes grants. A copy that is cut off here has its checksum but no file, so nobody takes it for one.
trap 'exit 0' TERM INT

rounds=0
while :; do
  pause=3
  if leads && gate; then
    if [ "$state" = open ]; then
      keep
      pause=$EVERY
      [ -z "${AT:-}" ] || pause=$(until_at)
      if [ -z "$kept" ] && [ "$pause" -gt "${SOON:-60}" ]; then pause=${SOON:-60}; fi
      # Just closed: load now.
      [ "$state" = open ] || pause=0
    else
      settle
    fi
    [ "$state" != open ] || rm -f "$work/why" "$work/refused"
  fi
  rm -f "$work/db" "$work/copy"
  rounds=$((rounds + 1))
  if [ -n "${ROUNDS:-}" ] && [ "$rounds" -ge "$ROUNDS" ]; then exit 0; fi
  rest "$pause"
done
