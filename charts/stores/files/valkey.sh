#!/bin/sh
# Forms the cluster if it is not formed, and makes on every node a user <name> for each installation, who reaches the keys
# <name>:* only. Safe to run again. The user of a name that is off the list is removed; its keys stay.
# Needs: NODES (host:port ...), FORM (yes or no), REPLICAS, INSTALLATIONS, /admin/cache-password,
# /installations/<name>/cache-password.
set -eu
[ -n "$(tr -d '\r\n' < /admin/cache-password)" ] || { echo "the cache-password of the administrator is empty"; exit 1; }
REDISCLI_AUTH=$(cat /admin/cache-password)
export REDISCLI_AUTH

# on <host:port> <command ...>
on() {
  node=$1
  shift
  valkey-cli -h "${node%:*}" -p "${node##*:}" --no-auth-warning "$@"
}

for node in $NODES; do
  tries=0
  until [ "$(on "$node" PING 2>/dev/null)" = PONG ]; do
    tries=$((tries + 1))
    if [ "$tries" -gt 100 ]; then echo "cache: $node does not answer the administrator"; exit 1; fi
    sleep 3
  done
done

first=${NODES%% *}
if [ "$FORM" = yes ] && ! on "$first" CLUSTER INFO | grep -q 'cluster_slots_assigned:16384'; then
  addresses=
  for node in $NODES; do
    address=$(getent hosts "${node%:*}" | awk '{ print $1; exit }')
    addresses="$addresses $address:${node##*:}"
  done
  # shellcheck disable=SC2086 # a list of addresses
  valkey-cli --no-auth-warning --cluster create $addresses --cluster-replicas "$REPLICAS" --cluster-yes
fi

# The commands an installation may send: cache.Rights in odin/pkg/cache/rights.go. Never add one that gives the names of
# keys whatever the user's pattern is (SCAN, KEYS, RANDOMKEY).
rights="+ping +info +command +client|setinfo +cluster|slots +cluster|shards +eval +evalsha +time
+get +getdel +set +del +exists +type +expire +pexpire +pttl +incr +incrby +sadd +srem +smembers +scard
+hget +hset +hsetnx +hmget +hgetall +hdel +hexists +hincrby +hkeys +hlen +hrandfield
+zadd +zrem +zscore +zcount +zrange +zrangebyscore +zremrangebyscore"

for node in $NODES; do
  for name in $INSTALLATIONS; do
    [ -n "$(tr -d '\r\n' < "/installations/$name/cache-password")" ] || { echo "the cache-password of $name is empty"; exit 1; }
    hash=$(tr -d '\r\n' < "/installations/$name/cache-password" | sha256sum | cut -d ' ' -f 1)
    # shellcheck disable=SC2086 # each right is an argument
    answer=$(on "$node" ACL SETUSER "$name" reset on "#$hash" "~$name:*" resetchannels $rights)
    if [ "$answer" != OK ]; then echo "cache: $node refused the user $name"; exit 1; fi
  done
  # A user this job made is known by its form: its keys begin with its own name.
  on "$node" ACL LIST | awk '$1 == "user" && $2 ~ /^[a-z][a-z0-9]*$/ && index($0, " ~" $2 ":* ") { print $2 }' | while read -r user; do
    case " $INSTALLATIONS " in *" $user "*) continue ;; esac
    on "$node" ACL DELUSER "$user" > /dev/null
    echo "cache: $user is off the list and has no access on $node; its keys stay"
  done
  if [ "$(on "$node" ACL SAVE 2>&1)" != OK ]; then
    if [ "$FORM" = yes ]; then echo "cache: $node did not save its users"; exit 1; fi
    echo "cache: $node has no file for its users and forgets them when it restarts; run this job again then"
  fi
done
echo "cache: ready for: $INSTALLATIONS"
