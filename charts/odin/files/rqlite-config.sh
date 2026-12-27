# Writes the file of users a node of rqlite starts with. Needs: RQLITE_PASSWORD, OUT (a folder in memory).
set -eu
umask 077
case $RQLITE_PASSWORD in *[!A-Za-z0-9_-]*) echo "rqlite: a password must be letters, digits, - and _"; exit 1 ;; esac
printf '[{"username":"odin","password":"%s","perms":["all"]},{"username":"*","perms":["ready"]}]' "$RQLITE_PASSWORD" > "$OUT/auth.json"
