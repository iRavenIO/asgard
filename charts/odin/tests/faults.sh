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
  rm -f "$T/garbage" "$T/slow" "$T/flip" "$T/full" "$T/damage" "$T/deny" "$T/slowlist" "$T/go"
  old=$(mktemp -d "$T/old.XXXXXX")
  mv "$T/store" "$old" && mkdir -p "$T/store/b"
  # The waits read the logs: each fault starts with empty ones.
  for log in "$T"/keeper?.log; do [ ! -f "$log" ] || mv "$log" "$old/"; done
  start_store
}
# A cluster with one row and one copy.
one_copy() { fresh; all_up; all_ready || no "no start"; sql "$schema"; wait_copies 1 || no "no copy"; }
leader() { for i in 1 2 3; do [ "$(curl -s -K "$T/auth" "http://$(http $i)/status?key=store.raft.state")" = '"Leader"' ] && echo $i && return; done; }
has_row() { case $(rows "${2:-1}") in *"$1"*) return 0 ;; *) return 1 ;; esac; }
found_leader() { first=$(leader); [ -n "$first" ]; }
new_lead() { now=$(leader); [ -n "$now" ] && [ "$now" != "$first" ]; }
# rqlite does not always hand the lead over at the first request.
stepped_down() { new_lead || { curl -s -K "$T/auth" -X POST "http://$(http "$first")/leader?wait" > /dev/null; new_lead; }; }
looked() { within 120 more "$decided" "$1" || no "the keeper did not look at the store"; }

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
  wait_copies 2 || no "no second copy"
  all_down
  all_up
  if all_ready && has_row 2; then ok "the newer data is loaded: $(rows)"; else no "clock: $(rows)"; fi
}
lead() {
  say "a node that lost the lead loads nothing over an open database"
  one_copy
  all_down
  echo 1 > "$T/slow"
  all_up
  within 120 test ! -f "$T/slow" || no "no download"
  within 120 found_leader || no "no leader"
  # No copy from here on: the row written below lies in the database and nowhere else, so none brings it back.
  touch "$T/full"
  within 120 stepped_down || no "the lead did not change"
  all_ready || no "the next leader did not open"
  curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d '["INSERT INTO t VALUES(99)"]' "http://$(http 1)/db/execute" > /dev/null
  # Only now the old keeper gets its download.
  touch "$T/go"
  within 120 grep -qE 'not loaded|open: loaded' "$T/keeper$first.log" || no "the old keeper does not say how its load ended"
  if has_row 99; then ok "the row written meanwhile is there"; else no "lead: the row is gone: $(rows)"; fi
  rm -f "$T/full"
}
newer() { open_on_all && has_row 2 "$halted"; }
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
  stop "$lead_now"; stop "$other"
  DIR=$old
  start "$halted"
  DIR=
  # The two new nodes only join: else they may form a cluster of their own, which is empty and not behind.
  EXPECT=0 JOIN=127.0.0.1:$((base + halted * 10 + 2))
  start "$lead_now"; start "$other"
  EXPECT= JOIN=
  # The nodes open with the older data first, then the keeper closes them and loads the copy.
  if within 120 newer; then ok "the newer copy is loaded: $(rows "$halted")"; else no "behind: $(rows "$halted")"; fi
}
list() {
  say "an answer that is no list opens nothing"
  fresh
  echo 1 > "$T/garbage"
  all_up
  looked 0
  if never_ready 20; then ok "no node ready"; else no "list: an empty database became ready"; fi
}
checksum() {
  say "one download with a wrong checksum does not pass over the newest copy"
  one_copy
  sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
  all_down
  echo 1 > "$T/flip"
  all_up
  if all_ready && has_row 2; then ok "the newest is loaded: $(rows)"; else no "checksum: $(rows)"; fi
}
full() {
  say "a full store still loses its old copies"
  one_copy
  many 8 || no "too few copies"
  echo 1 > "$T/full"
  old=$(copies | head -n 2)
  failures=$(said 'the copy is not kept')
  sql '["INSERT INTO t VALUES(2)"]'
  # Aged only once a copy has failed: a round that can still store would thin them too.
  within 120 more 'the copy is not kept' "$failures" || no "no copy failed"
  age 2
  if within 120 test ! -f "$(echo "$old" | head -n 1)"; then ok "an old copy is removed: $(copies | wc -l) left"; else no "full: nothing removed"; fi
}
damaged() {
  say "a copy that the store damaged does not count"
  one_copy
  echo 1 > "$T/damage"
  refused=$(said 'does not come back')
  sql '["INSERT INTO t VALUES(2)"]'
  within 120 more 'does not come back' "$refused" || no "the damaged copy was not noticed"
  kept=$(said '^keeper: kept ')
  mv "$T/damage" "$T/damage.was"
  within 120 more '^keeper: kept ' "$kept" || no "no good copy"
  all_down
  all_up
  if all_ready && has_row 2; then ok "the change is in a good copy: $(rows)"; else no "damaged: $(rows)"; fi
}
stale() {
  say "a keeper that lost the lead writes nothing over the gate of the next one"
  fresh
  # A leader looks at the store only now and then: nothing raises the number again before it sees what was written.
  EVERY=20
  echo 1 > "$T/slowlist"
  all_up
  within 120 test ! -f "$T/slowlist" || no "no list"
  within 120 found_leader || no "no leader"
  within 120 stepped_down || no "the lead did not change"
  all_ready || no "the next leader did not open"
  sql "$schema"; wait_copies 1 || no "no copy"
  # From here on no copy can be stored: the row below is in the database and nowhere else.
  touch "$T/full"
  curl -sf -K "$T/auth" -H 'Content-Type: application/json' -d '["INSERT INTO t VALUES(99)"]' "http://$(http 1)/db/execute" > /dev/null
  # Only now the old keeper gets its list.
  touch "$T/go"
  # A fixed time: the next leader must look again, and a right keeper says nothing about the late list.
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
  for from in "$T/aside/old.sqlite" rqlite/odin-backup/one.sqlite; do
    have=$(copies | wc -l)
    sql '["INSERT INTO t VALUES(3)"]'
    wait_copies $((have + 1)) || no "no copy before the restore"
    SELF=$(http 2) RESTORE_WAIT=120 perl -e 'alarm 300; exec @ARGV' sh "$T/keeper.sh" restore "$from" > "$T/restore.log" 2>&1
    status=$?
    # A fixed time: the loaded backup must not be replaced afterwards.
    sleep 8
    if [ "$status" = 0 ] && all_ready && [ "$(rows)" = '"1"' ]; then ok "restored from ${from##*/}, and it stays"; else no "restore ${from##*/}: status $status, rows $(rows)"; fi
  done
}
reopened() { more 'THE DATABASE IS CLOSED' "$closed" && more 'the database is open' "$opened" && ready 1; }
quick() {
  say "a database that was closed is loaded at once, not a whole interval later"
  one_copy
  curl -sf -K "$T/auth" -o "$T/aside/now.sqlite" "http://$(http 1)/db/backup"
  kill "$k1" "$k2" "$k3" && wait "$k1" "$k2" "$k3"
  n=000000000500
  cp "$T/aside/now.sqlite" "$T/store/b/rqlite/tnt_test/auto/$n.sqlite"
  sha256sum < "$T/aside/now.sqlite" | cut -c1-64 > "$T/store/b/rqlite/tnt_test/auto/$n.sqlite.sha256"
  closed=$(said 'THE DATABASE IS CLOSED') opened=$(said 'the database is open')
  # New keepers look at once and then not for far longer than the wait below: no speed of a machine is measured.
  EVERY=600
  export SOON=600
  keeper 1; keeper 2; keeper 3
  # The log is read, not the gate: it is closed for a moment only.
  if within 120 reopened; then ok "closed and open again long before the next round"; else no "quick: not closed and open again"; fi
  EVERY=1
  unset SOON
}
cannot() {
  say "a copy that cannot be given is passed over only on the word of the operator"
  one_copy
  sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
  all_down
  newest=$(copies | tail -n 1); n=${newest##*/}; n=${n%.sqlite}; n=${n#"${n%%[!0]*}"}
  printf '%s\n' "${newest##*/}" > "$T/deny"
  seen=$(said 'cannot be loaded|the database is open')
  all_up
  within 120 more 'cannot be loaded|the database is open' "$seen" || no "the keeper did not give up on the copy"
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
  seen=$(said "$decided")
  echo x > "$T/store/b/rqlite/tnt_test/auto/000000000500.sqlite"
  echo y > "$T/store/b/rqlite/tnt_test/auto/000000000500.sqlite.sha256"
  looked "$seen"
  if never_ready 10; then ok "closed until the operator says"; else no "ahead: it opened by itself"; fi
}

for t in ${*:-clock lead behind list checksum full damaged stale restore quick cannot ahead}; do "$t"; done
echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
