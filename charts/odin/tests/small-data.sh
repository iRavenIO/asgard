#!/bin/sh
# The small data of the chart against three rqlited on this computer and the store of store.py:
#   charts/odin/tests/small-data.sh
# Needs rqlited, curl, python3 and sha256sum. Everything lies in a new folder under /tmp, which stays for reading.
set -u
. "$(dirname "$0")/cluster.sh"

say "first start"
start_store
all_up
if all_ready && [ "$(how)" = '"a new installation"' ]; then ok "an empty store: open as a new installation"; else no "first start: $(how)"; fi
# The keeper notes that it has looked also when there is nothing to copy.
within 120 test -f "$T/store/b/rqlite/tnt_test/alive" || no "the keeper did not look"
[ -z "$(copies)" ] && ok "no copy of data without tables of a product" || no "a copy of nothing"
sql '["CREATE TABLE odin_schema_migration(number)","CREATE TABLE t(v)","INSERT INTO t VALUES(1)"]'
within 120 test -f "$T/store/b/rqlite/tnt_test/expected"
if wait_copies 1 && [ -f "$T/store/b/rqlite/tnt_test/expected" ] && [ -f "$T/store/b/rqlite/tnt_test/alive" ]; then ok "a copy with its checksum"; else no "no copy"; fi

say "restart with a good copy"
all_down
all_up
if all_ready && [ "$(rows)" = '"1"' ] && [ "$(rows 3)" = '"1"' ]; then ok "loaded on all nodes: $(how)"; else no "restart: $(rows)"; fi

say "the newest copy is broken, the one before it is half"
sql '["INSERT INTO t VALUES(2)"]'; wait_copies 2 || no "no second copy"
sql '["INSERT INTO t VALUES(3)"]'; wait_copies 3 || no "no third copy"
all_down
newest=$(copies | tail -n 1)
second=$(copies | tail -n 2 | head -n 1)
head -c 3000 "$newest" > "$T/aside/cut" && cp "$T/aside/cut" "$newest"
mv "$second.sha256" "$T/aside/sum"
all_up
if all_ready && [ "$(rows)" = '"1"' ]; then ok "the newest whole copy is loaded"; else no "broken newest: $(rows)"; fi
if grep -qh 'its checksum is wrong' "$T"/keeper?.log && grep -qh 'its upload did not end' "$T"/keeper?.log; then ok "both are told: $(how)"; else no "not told"; fi

say "no whole copy, although one is expected"
all_down
mv "$T/store/b/rqlite/tnt_test/auto" "$T/aside/auto"
before=$(snapshot)
seen=$(said "$decided")
all_up
within 120 more "$decided" "$seen" || no "the keeper did not look at the store"
if never_ready 25; then ok "no node ready"; else no "an empty database became ready"; fi
if grep -qh 'although one is expected' "$T"/keeper?.log; then ok "told"; else no "not told"; fi
[ "$(snapshot)" = "$before" ] && ok "the store is as it was" || no "the store was written"
all_down
mv "$T/aside/auto" "$T/store/b/rqlite/tnt_test/auto"
mv "$T/store/b/rqlite/tnt_test/expected" "$T/aside/expected"
cp -R "$T/store/b/rqlite/tnt_test/auto" "$T/aside/good"
for f in $(copies); do cp "$T/aside/cut" "$f"; done
seen=$(said "$decided")
all_up
within 120 more "$decided" "$seen" || no "the keeper did not look at the store"
if never_ready 20; then ok "only broken copies, no marker: no node ready"; else no "broken copies, and ready"; fi
all_down

say "a missing bucket, then the store away"
mv "$T/store/b" "$T/aside/b"
seen=$(said "$decided")
all_up
within 120 more "$decided" "$seen" || no "the keeper did not look at the store"
if never_ready 20; then ok "a missing bucket is not an empty one"; else no "ready without a bucket"; fi
all_down
stop_store
mv "$T/aside/b" "$T/store/b"
seen=$(said "$decided")
all_up
within 120 more "$decided" "$seen" || no "the keeper did not look at the store"
if never_ready 20; then ok "the store away: no node ready"; else no "ready without the store"; fi
# The copies as they were before they were broken.
cp -R "$T/aside/good/." "$T/store/b/rqlite/tnt_test/auto/"
start_store
if all_ready && [ "$(rows)" = '"1"' ]; then ok "the store is back: $(how)"; else no "not loaded after the store came back"; fi

say "two of three nodes gone"
have=$(copies | wc -l)
sql '["INSERT INTO t VALUES(4)"]'
wait_copies $((have + 1)) || no "no copy of the row"
had=$(rows)
[ "$had" = '"1,4"' ] || no "the row is not there: $had"
stop 2; stop 3
# A fixed time: the one node that is left gets the chance to do harm.
sleep 5
n=$(copies | wc -l)
start 2; start 3
if all_ready && [ "$(rows 2)" = "$had" ] && [ "$(rows 3)" = "$had" ]; then ok "the two come back with the data of the one: $had"; else no "after two gone: $(rows) $(rows 2), had $had"; fi
[ "$(copies | wc -l)" -ge "$n" ] && ok "no copy was lost" || no "copies lost"

say "old copies are thinned"
many 9 || no "too few copies"
old=$(copies | head -n 3)
# All but the newest are old, so that only the rule of the five newest keeps four of them.
age $(($(copies | wc -l) - 1))
sql '["INSERT INTO t VALUES(5)"]'
left() { for f in $old; do [ -f "$f" ] && echo "$f"; done | wc -l; }
thinned() { [ "$(left)" -lt 2 ]; }
within 120 thinned
[ "$(copies | wc -l)" -ge 5 ] && [ "$(left)" -lt 2 ] && ok "old copies removed, the five newest stay ($(copies | wc -l) left)" || no "thinning: $(copies | wc -l) copies, $(left) old"

echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
