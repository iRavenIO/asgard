# Fails when the keeper has not seen all data in a copy for MOST seconds. Needs: what lib.sh needs, PREFIX, MOST.
set -eu
status=$(s3 "$PREFIX/alive" -o "$work/alive")
if [ "$status" != 200 ]; then echo "backup: the object store answers $status for $PREFIX/alive"; exit 1; fi
age=$(($(date -u +%s) - $(tr -dc 0-9 < "$work/alive")))
rm -rf "$work"
echo "backup: all data was in a copy $age seconds ago"
if [ "$age" -gt "$MOST" ]; then echo "backup: too old"; exit 1; fi
