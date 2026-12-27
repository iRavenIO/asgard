#!/bin/sh
# Faults that the keeper once had, each made again.
#   tests/faults.sh [clock lead behind list checksum full damaged stale restore quick cannot ahead]
# FILES names another folder of the scripts, to see a test fail on an earlier state of the chart.
set -u
. "$(dirname "$0")/cluster.sh"
schema='["CREATE TABLE odin_schema_migration(number)","CREATE TABLE t(v)","INSERT INTO t VALUES(1)"]'
fresh() {
  all_down
  [ -n "$store" ] && stop_store
  rm -f "$T/garbage" "$T/slow" "$T/flip" "$T/full" "$T/damage" "$T/deny" "$T/slowlist"
  mv "$T/store" "$(mktemp -d "$T/old.XXXXXX")" && mkdir -p "$T/store/b"
  start_store
}
# A cluster with one row and one copy.
one_copy() { fresh; all_up; all_ready || no "no start"; sql "$schema"; wait_copies 1 || no "no copy"; sleep 2; }
leader() { for i in 1 2 3; do [ "$(curl -s -K "$T/auth" "http://$(http $i)/status?key=store.raft.state")" = '"Leader"' ] && echo $i && return; done; }
has_row() { case $(rows "${2:-1}") in *"$1"*) return 0 ;; *) return 1 ;; esac; }

clock() {
  say "a clock that runs ahead does not decide which copy is the newest"
  mkdir -p "$T/bin"
  printf '#!/bin/sh\nif [ -f %s/ahead ] && [ "$1 $2" = "-u +%%Y%%m%%dT%%H%%M%%SZ" ]; then echo 20991231T000000Z; else exec /bin/date "$@"; fi\n' "$T" > "$T/bin/date"
  chmod +x "$T/bin/date"
  touch "$T/ahead"
  PATH="$T/bin:$PATH"
  one_copy
  mv "$T/ahead" "$T/was-ahead"
  sql '["INSERT INTO t VALUES(2)"]'
  wait_copies 2 || sleep 5
  sleep 3
  all_down
  all_up
  if all_ready && has_row 2; then ok "the newer data is loaded: $(rows)"; else no "clock: $(rows)"; fi
}
lead() {
  say "a node that lost the lead loads nothing over an open database"
  one_copy
  all_down
  echo 20 > "$T/slow"
  all_up
  i=0; while [ -f "$T/slow" ] && [ "$i" -lt 60 ]; do i=$((i + 1)); sleep 1; done
  first=$(leader)
  curl -s -K "$T/auth" -X POST "http://$(http "$first")/leader?wait" > /dev/null
  sleep 2
  [ "$(leader)" != "$first" ] || no "the lead did not change"
  all_ready || no "the next leader did not open"
  curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d '["INSERT INTO t VALUES(99)"]' "http://$(http 1)/db/execute" > /dev/null
  sleep 25
  if has_row 99; then ok "the row written meanwhile is there"; else no "lead: the row is gone: $(rows)"; fi
}
behind() {
  say "a node that was behind does not bring back older data"
  one_copy
  lead_now=$(leader)
  set -- $(for i in 1 2 3; do [ "$i" = "$lead_now" ] || echo "$i"; done)
  halted=$1 other=$2
  eval "old=\$d$halted"
  stop "$halted"
  curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d '["INSERT INTO t VALUES(2)"]' "http://$(http "$lead_now")/db/execute" > /dev/null
  wait_copies 2 || no "no second copy"
  sleep 3
  stop "$lead_now"; stop "$other"
  DIR=$old
  start "$halted"
  DIR=
  start "$lead_now"; start "$other"
  sleep 20
  if all_ready && has_row 2 "$halted"; then ok "the newer copy is loaded: $(rows "$halted")"; else no "behind: $(rows "$halted")"; fi
}
list() {
  say "an answer that is no list opens nothing"
  fresh
  echo 1 > "$T/garbage"
  all_up
  if never_ready 20; then ok "no node ready"; else no "list: an empty database became ready"; fi
}
checksum() {
  say "one download with a wrong checksum does not pass over the newest copy"
  one_copy
  sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
  sleep 3
  all_down
  echo 1 > "$T/flip"
  all_up
  if all_ready && has_row 2; then ok "the newest is loaded: $(rows)"; else no "checksum: $(rows)"; fi
}
full() {
  say "a full store still loses its old copies"
  one_copy
  many 8
  echo 1 > "$T/full"
  old=$(copies | head -n 2)
  age 2
  sleep 2
  sql '["INSERT INTO t VALUES(2)"]'
  i=0; while [ -f "$(echo "$old" | head -n 1)" ] && [ "$i" -lt 40 ]; do i=$((i + 1)); sleep 1; done
  if [ ! -f "$(echo "$old" | head -n 1)" ]; then ok "an old copy is removed: $(copies | wc -l) left"; else no "full: nothing removed"; fi
}
damaged() {
  say "a copy that the store damaged does not count"
  one_copy
  echo 1 > "$T/damage"
  sql '["INSERT INTO t VALUES(2)"]'
  sleep 8
  mv "$T/damage" "$T/damage.was"
  sleep 8
  all_down
  all_up
  if all_ready && has_row 2; then ok "the change is in a good copy: $(rows)"; else no "damaged: $(rows)"; fi
}
stale() {
  say "a keeper that lost the lead writes nothing over the gate of the next one"
  fresh
  # A leader looks at the store only now and then: nothing raises the number again before it sees what was written.
  EVERY=20
  echo 40 > "$T/slowlist"
  all_up
  i=0; while [ -f "$T/slowlist" ] && [ "$i" -lt 60 ]; do i=$((i + 1)); sleep 1; done
  first=$(leader)
  curl -s -K "$T/auth" -X POST "http://$(http "$first")/leader?wait" > /dev/null
  sleep 2
  [ "$(leader)" != "$first" ] || no "the lead did not change"
  all_ready || no "the next leader did not open"
  sql "$schema"; wait_copies 1 || no "no copy"
  # From here on no copy can be stored: the row below is in the database and nowhere else.
  touch "$T/full"
  sleep 3
  curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d '["INSERT INTO t VALUES(99)"]' "http://$(http 1)/db/execute" > /dev/null
  sleep 45
  if all_ready && has_row 99; then ok "the row written meanwhile is there: $(rows)"; else no "stale: the row is gone: $(rows)"; fi
  rm -f "$T/full"
  EVERY=1
}
restore() {
  say "a backup is loaded with the one command restore, and it stays"
  one_copy
  curl -sf -K "$T/auth" -o "$T/aside/old.sqlite" "http://$(http 1)/db/backup"
  mkdir -p "$T/store/b/rqlite/odin-backup" && cp "$T/aside/old.sqlite" "$T/store/b/rqlite/odin-backup/one.sqlite"
  sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
  sleep 3
  for from in "$T/aside/old.sqlite" rqlite/odin-backup/one.sqlite; do
    sql '["INSERT INTO t VALUES(3)"]'
    sleep 3
    SELF=$(http 2) RESTORE_WAIT=60 perl -e 'alarm 90; exec @ARGV' sh "$T/keeper.sh" restore "$from" > "$T/restore.log" 2>&1
    status=$?
    sleep 8
    if [ "$status" = 0 ] && all_ready && [ "$(rows)" = '"1"' ]; then ok "restored from ${from##*/}, and it stays"; else no "restore ${from##*/}: status $status, rows $(rows)"; fi
  done
}
quick() {
  say "a database that was closed is loaded at once, not a whole interval later"
  EVERY=20
  one_copy
  printf 'x\n' > "$T/aside/x"
  SELF=$(http 1) RESTORE_WAIT=60
  curl -sf -K "$T/auth" -o "$T/aside/now.sqlite" "http://$(http 1)/db/backup"
  n=000000000500
  # The log is read, not the gate: on a fast machine it is closed for a moment only.
  logged() { cat "$T"/keeper?.log | grep -c "$1" || :; }
  closed=$(logged 'THE DATABASE IS CLOSED') opened=$(logged 'the database is open')
  cp "$T/aside/now.sqlite" "$T/store/b/rqlite/tnt_test/auto/$n.sqlite"
  sha256sum < "$T/aside/now.sqlite" | cut -c1-64 > "$T/store/b/rqlite/tnt_test/auto/$n.sqlite.sha256"
  i=0; while [ "$(logged 'THE DATABASE IS CLOSED')" -le "$closed" ] && [ "$i" -lt 600 ]; do i=$((i + 1)); sleep 0.1; done
  [ "$i" -lt 600 ] || no "it was not closed"
  i=0; until [ "$(logged 'the database is open')" -gt "$opened" ] && ready 1; do i=$((i + 1)); [ "$i" -gt 60 ] && break; sleep 1; done
  if [ "$i" -le 8 ]; then ok "open again after $i seconds"; else no "quick: closed for $i seconds"; fi
  EVERY=1
}
cannot() {
  say "a copy that cannot be given is passed over only on the word of the operator"
  one_copy
  sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
  sleep 3
  all_down
  newest=$(copies | tail -n 1); n=${newest##*/}; n=${n%.sqlite}; n=${n#"${n%%[!0]*}"}
  printf '%s\n' "${newest##*/}" > "$T/deny"
  all_up
  if never_ready 25; then ok "the gate stays closed"; else no "cannot: it opened with $(rows)"; fi
  why=$(for i in 1 2 3; do SELF=$(http $i) WORK=$T/none sh "$files/ready.sh"; done; grep -h 'cannot be loaded' "$T"/keeper?.log | tail -n 1)
  case $why in *"rqlite.passOver to $n"*) ok "told what to set" ;; *) no "cannot: not told: $why" ;; esac
  all_down
  PASS_OVER=$n; export PASS_OVER
  all_up
  if all_ready && [ "$(rows)" = '"1"' ]; then ok "allowed: the older copy is loaded"; else no "allowed: $(rows)"; fi
  PASS_OVER=0
}
ahead() {
  say "a broken copy ahead does not open the gate"
  one_copy
  echo x > "$T/store/b/rqlite/tnt_test/auto/000000000500.sqlite"
  echo y > "$T/store/b/rqlite/tnt_test/auto/000000000500.sqlite.sha256"
  sleep 15
  if never_ready 10; then ok "closed until the operator says"; else no "ahead: it opened by itself"; fi
}

for t in ${*:-clock lead behind list checksum full damaged stale restore quick cannot ahead}; do "$t"; done
echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
