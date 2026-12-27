#!/bin/sh
# Makes the databases <name>_odin, <name>_huginn and <name>_saga of each installation, and a user <name> with rights on
# those only. Safe to run again. The user of a name that is off the list can no longer sign in; its databases stay.
# Needs: ENDPOINT, ADMIN_USER, INSTALLATIONS, GRAFANA (those of them whose user for Grafana may sign in), /admin/trace-store-password, /installations/<name>/trace-store-password.
set -eu
[ -n "$(tr -d '\r\n' < /admin/trace-store-password)" ] || { echo "the trace-store-password of the administrator is empty"; exit 1; }
umask 077
work=$(mktemp -d)
printf 'X-ClickHouse-User: %s\nX-ClickHouse-Key: %s\n' "$ADMIN_USER" "$(cat /admin/trace-store-password)" > "$work/auth"

# ask reads one statement from the input and prints the answer. A refused statement is not shown: it may hold a hash.
ask() {
  status=$(curl -s -o "$work/answer" -w '%{http_code}' --max-time 60 -H "@$work/auth" --data-binary @- "$ENDPOINT/") || status=000
  if [ "$status" != 200 ]; then
    echo "trace store: status $status, $(grep -oE '^Code: [0-9]+' "$work/answer" 2>/dev/null | head -n 1)" >&2
    return 1
  fi
  cat "$work/answer"
}

tries=0
until [ "$(echo 'SELECT 1' | ask 2>/dev/null)" = 1 ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 100 ]; then echo "trace store: no answer to the administrator"; exit 1; fi
  sleep 3
done

# The role gives nothing. It marks the users this job made, so that it never touches another.
echo 'CREATE ROLE IF NOT EXISTS odin_installation' | ask

for name in $INSTALLATIONS; do
  [ -n "$(tr -d '\r\n' < "/installations/$name/trace-store-password")" ] || { echo "the trace-store-password of $name is empty"; exit 1; }
  hash=$(tr -d '\r\n' < "/installations/$name/trace-store-password" | sha256sum | cut -d ' ' -f 1)
  echo "CREATE USER IF NOT EXISTS $name IDENTIFIED WITH sha256_hash BY '$hash'" | ask
  echo "ALTER USER $name IDENTIFIED WITH sha256_hash BY '$hash' HOST ANY" | ask
  echo "GRANT odin_installation TO $name" | ask
  for product in odin huginn saga; do
    echo "CREATE DATABASE IF NOT EXISTS ${name}_$product" | ask
    # The three products share the user. Saga's migrations give the user for Grafana what it may read, so the
    # rights may be passed on. The list is that of saga's test of two installations on one server.
    echo "GRANT SELECT, INSERT, ALTER, CREATE TABLE, CREATE VIEW, DROP TABLE, DROP VIEW, OPTIMIZE ON ${name}_$product.* TO $name WITH GRANT OPTION" | ask
  done
  # Saga asks here whether a removal is done. The server shows a user only the rows of tables it has rights on:
  # tests/mutations.sh. The columns are those that saga's internal/chq/mutate.go reads.
  echo "GRANT SELECT(database, table, mutation_id, command, is_done, latest_fail_reason) ON system.mutations TO $name" | ask
  echo "GRANT CREATE USER, ALTER USER ON ${name}_odin_grafana TO $name" | ask
  # The user for Grafana is made here first, so that Saga's migration keeps it. A second lock beside "no password": from
  # no host, unless the list says that this installation uses Grafana. Setting its password does not change the hosts.
  case " ${GRAFANA:-} " in *" $name "*) hosts=ANY ;; *) hosts=NONE ;; esac
  echo "CREATE USER IF NOT EXISTS ${name}_odin_grafana IDENTIFIED WITH no_authentication HOST $hosts" | ask
  echo "ALTER USER ${name}_odin_grafana HOST $hosts" | ask
  echo "trace store: $name is ready"
done

for user in $(echo "SELECT DISTINCT user_name FROM system.role_grants WHERE granted_role_name = 'odin_installation' AND user_name IS NOT NULL" | ask); do
  case " $INSTALLATIONS " in *" $user "*) continue ;; esac
  echo "ALTER USER $user IDENTIFIED WITH no_authentication HOST NONE" | ask
  echo "ALTER USER IF EXISTS ${user}_odin_grafana IDENTIFIED WITH no_authentication HOST NONE" | ask
  echo "trace store: $user is off the list and has no access; its databases stay"
done
rm -rf "$work"
