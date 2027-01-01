#!/bin/sh
# The first proof, on a cluster of this computer: installation, upgrade, rollback and a full stop of rqlite, and the cluster
# is removed at the end.
#   REGISTRY=localhost/iraven [RELEASE=0.5.2] [NEXT=0.6.0] [DISK=yes] [QUEUE=small] [GUEST=<image>] [VALUES=<file>] [ENGINE=docker] [KEEP=yes] proof/local.sh
# GUEST is an image of Pi Roam with its plugin: instead of the steps after the installation, guest.sh proves that guest. VALUES are
# more values of charts/odin, such as an image under another name.
# With DISK one node of rqlite keeps the data on a volume and makes one copy a day. QUEUE=small needs programs of 0.5.1 or later.
# The images of the products, rqlite, curl, nginx and the stores must be on this computer already, in $ENGINE: none is built
# or pulled here. kind pulls its own node image if it is not here yet. With NEXT the upgrade goes to that release and both
# ways back are walked; without it only a value changes, the steps of `odin upgrade` find nothing to do, and `restore` is
# shown with a backup taken here. With DISK the volume of rqlite is lost at the end: the copy of the day comes back, and with
# an empty store of copies the pod stays not ready. Everything made is named odin-proof: the cluster and, with docker, its network.
# It never touches another cluster: it refuses to run while the current context is another one than kind-odin-proof.
set -eu
CLUSTER=odin-proof
CONTEXT=kind-$CLUSTER
ENGINE=${ENGINE:-podman}
charts=$(cd "$(dirname "$0")/.." && pwd)
stop() { echo "local: $*" >&2; exit 1; }
say() { echo "== $*"; }

now=$(kubectl config current-context 2> /dev/null || true)
if [ -n "$now" ] && [ "$now" != "$CONTEXT" ]; then
  stop "the current context is $now, not $CONTEXT. Run with an empty kubeconfig: KUBECONFIG=\$(mktemp) proof/local.sh"
fi
k() { kubectl --context "$CONTEXT" "$@"; }
h() { helm --kube-context "$CONTEXT" "$@"; }
for tool in kind kubectl helm openssl curl "$ENGINE"; do command -v "$tool" > /dev/null || stop "$tool is not installed"; done
[ -n "${REGISTRY:-}" ] || stop "REGISTRY says under which name the images of the products are here, such as localhost/iraven"
if [ "$ENGINE" != docker ]; then export KIND_EXPERIMENTAL_PROVIDER="$ENGINE"; fi
# A network of its own instead of the network "kind", which other clusters share.
export KIND_EXPERIMENTAL_DOCKER_NETWORK=$CLUSTER KIND_EXPERIMENTAL_PODMAN_NETWORK=$CLUSTER

T=$(mktemp -d /tmp/odin-local.XXXXXX)
more= stores= nodes="0 1 2"
if [ -n "${RELEASE:-}" ]; then more="$more --set release=$RELEASE"; fi
if [ "${DISK:-}" = yes ]; then nodes=0 more="$more --set rqlite.nodes=1,rqlite.storage.size=1Gi,rqlite.backupEvery=24h"; fi
# A quota, counted for this installation as charts/odin/README.md counts: the roll-outs and the jobs of the proof fit in it.
if [ "${DISK:-}" = yes ]; then more="$more --set-json=quota={\"enabled\":true,\"hard\":{\"requests.cpu\":\"365m\",\"requests.memory\":\"912Mi\",\"limits.memory\":\"4320Mi\"}}"; fi
if [ "${QUEUE:-}" = small ]; then more="$more --set stores.queue.size=small" stores="--set nats.roomOfEach=small,nats.storage=2Gi"; fi
if [ -n "${GUEST:-}" ]; then nodes=0 more="$more -f $charts/proof/guest.yaml"; fi
if [ -n "${VALUES:-}" ]; then more="$more -f $VALUES"; fi
odin() { echo "$charts/odin -n odin-north -f $charts/proof/local-north.yaml --set images.registry=$REGISTRY $more"; }
{
  # shellcheck disable=SC2086 # empty or two words
  helm template stores "$charts/stores" -n odin-stores -f "$charts/proof/local-stores.yaml" $stores
  # shellcheck disable=SC2046
  helm template north $(odin)
  # shellcheck disable=SC2046
  if [ -n "${NEXT:-}" ]; then helm template north $(odin) --set release="$NEXT" --is-upgrade; fi
  if [ -n "${GUEST:-}" ]; then echo "image: $GUEST"; fi
} | sed -n 's/^ *image: *"\{0,1\}\([^" ]*\)"\{0,1\}$/\1/p' | sort -u > "$T/images"
missing=
while read -r image; do "$ENGINE" image inspect "$image" > /dev/null 2>&1 || missing="$missing $image"; done < "$T/images"
[ -z "$missing" ] || stop "these images are not on this computer:$missing"

if kind get clusters 2> /dev/null | grep -qx "$CLUSTER"; then
  stop "a cluster $CLUSTER is there already: kind delete cluster --name $CLUSTER"
fi
had_network=
"$ENGINE" network inspect "$CLUSTER" > /dev/null 2>&1 && had_network=yes
forward=
end() {
  status=$?
  trap - EXIT
  [ -z "$forward" ] || kill "$forward" 2> /dev/null || true
  # The keys made here go however the script ends.
  rm -rf "$T/certs" "$T/image.tar" "$T/backup.sqlite" "$T/pi-roam.tar"
  if [ "$status" != 0 ]; then
    k get pods,jobs -A > "$T/state" 2>&1 || true
    for pod in $nodes; do k -n odin-north logs "north-rqlite-$pod" -c keeper > "$T/keeper$pod.log" 2>&1 || true; done
    if [ -n "${GUEST:-}" ]; then
      # Anything as long as a key goes: Pi Roam prints an owner link at its start.
      {
        k get events -A --sort-by=.lastTimestamp | tail -n 60
        k -n odin-north describe pods -l app.kubernetes.io/name=pi-roam
        for pod in $(k get pods -A -o 'jsonpath={range .items[?(@.status.phase!="Succeeded")]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}' | grep '^odin-'); do
          echo "== $pod"
          k -n "${pod%%/*}" logs "${pod#*/}" --all-containers --tail=40
        done
      } 2>&1 | sed -E 's/[A-Za-z0-9_-]{32,}/<long word>/g' > "$T/guest.log" || true
    fi
    echo "local: it failed; what was there is in $T" >&2
  fi
  if [ "${KEEP:-}" = yes ]; then
    echo "local: the cluster stays: ${KIND_EXPERIMENTAL_PROVIDER:+KIND_EXPERIMENTAL_PROVIDER=$KIND_EXPERIMENTAL_PROVIDER }kind delete cluster --name $CLUSTER, then $ENGINE network rm $CLUSTER"
  else
    kind delete cluster --name "$CLUSTER"
    [ -n "$had_network" ] || "$ENGINE" network rm "$CLUSTER" > /dev/null 2>&1 || true
  fi
  exit "$status"
}
trap end EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
say "the cluster"
# On a busy computer the API server needs more than the minute that kubeadm gives it.
kind create cluster --name "$CLUSTER" --wait 10m --config - <<END
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
kubeadmConfigPatches:
  - |
    kind: InitConfiguration
    timeouts: {controlPlaneComponentHealthCheck: 10m, kubernetesAPICall: 10m}
END
[ "$(kubectl config current-context)" = "$CONTEXT" ] || stop "the new cluster is not the current context"
# Docker keeps the list of all platforms of an image and the layers of this one, and kind cannot load such a file.
platform=
[ "$ENGINE" != docker ] || platform=--platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')
load() {
  # shellcheck disable=SC2086 # empty or one option
  "$ENGINE" save $platform -o "$T/image.tar" "$1"
  kind load image-archive "$T/image.tar" --name "$CLUSTER"
  rm -f "$T/image.tar"
}
while read -r image; do
  # The guest goes there with the authority of the proof in it: guest.sh.
  if [ "$image" != "${GUEST:-}" ]; then load "$image"; fi
done < "$T/images"

say "secrets, made now and given on standard input"
r() { openssl rand -hex 24; }
secret() { k -n "$1" create secret generic "$2" --from-env-file=/dev/stdin; }
k create namespace odin-stores
k create namespace odin-north
secret odin-stores stores-admin <<END
cache-password=$(r)
trace-store-password=$(r)
object-store-access-key=$(r)
object-store-secret-key=$(r)
queue-route-password=$(r)
key-service-unseal-key=$(openssl rand -hex 16)
END
c=$(r) q=$(r) t=$(r) o=$(r)
secret odin-stores north-stores <<END
cache-password=$c
queue-password=$q
trace-store-password=$t
object-store-secret-key=$o
END
secret odin-north north-odin <<END
rqlite-password=$(r)
cache-password=$c
queue-password=$q
trace-store-password=$t
object-store-secret-key=$o
END
owner_password=$(r)
secret odin-north north-setup <<END
password=$owner_password
END
sh "$charts/proof/certs.sh" "$T/certs" north
k -n odin-north create secret tls north-tls --cert="$T/certs/north.crt" --key="$T/certs/north.key"
k -n odin-north create configmap proof-ca --from-file=ca.crt="$T/certs/ca.crt"

reaches() {
  # kubectl itself, not k: ending the shell of a function leaves its kubectl behind, and the next check would use that one.
  kubectl --context "$CONTEXT" -n odin-north port-forward svc/north-entry 14443:443 > "$T/forward.log" 2>&1 &
  forward=$!
  sleep 3
  code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$T/certs/ca.crt" --resolve north-entry.odin-north.svc:14443:127.0.0.1 \
    https://north-entry.odin-north.svc:14443/odin/v1/brand) || code=000
  # One that has ended by itself says why.
  kill "$forward" 2> /dev/null || cat "$T/forward.log" >&2
  wait "$forward" 2> /dev/null || true
  forward=
  [ "$code" = 200 ] || stop "$1: the entry answers $code"
  echo "local: $1: the entry answers over https"
}
# query <statement>: the answer of rqlite, asked from inside a pod of it.
query() {
  k -n odin-north exec north-rqlite-0 -c keeper -- sh -c \
    'printf "user = \"odin:%s\"\n" "$RQLITE_PASSWORD" | curl -sf -K - --get --data-urlencode "q=$1" "http://127.0.0.1:4001/db/query?level=strong"' query "$1" |
    sed -n 's/.*"values":\(\[\[.*\]\]\).*/\1/p'
}
ready() {
  k -n odin-north rollout status statefulset/north-rqlite --timeout 10m
  k -n odin-north wait --for=condition=available deployment --all --timeout 10m
}

say "installation"
# shellcheck disable=SC2086 # empty or two words
h install stores "$charts/stores" -n odin-stores -f "$charts/proof/local-stores.yaml" $stores --timeout 15m --wait --wait-for-jobs
# shellcheck disable=SC2046
h install north $(odin) --timeout 15m --wait --wait-for-jobs
ready
reaches "installed"
installed() { query "SELECT version FROM odin_install"; }
first=$(installed)
[ -n "$first" ] || stop "rqlite does not say what is installed"

# upgrade <more values>
upgrade() {
  # shellcheck disable=SC2046
  h upgrade north $(odin) "$@" --timeout 40m --wait
  ready
  reaches "upgraded"
}
back() {
  h rollback north 1 -n odin-north --force-conflicts --timeout 15m --wait
  ready
  reaches "rolled back"
  [ "$(installed)" = "$first" ] || stop "after the way back the installation says $(installed), before it $first"
}
if [ -n "${GUEST:-}" ]; then
  . "$charts/proof/guest.sh"
  say "all of it passed"
  exit 0
fi
restore() { k -n odin-north exec -i north-rqlite-0 -c keeper -- sh /scripts/keeper.sh restore "$@"; }

if [ -n "${NEXT:-}" ]; then
  say "an upgrade that stops before finish goes back by helm rollback"
  upgrade --set release="$NEXT" --set upgrade.finish=false
  # The backup is taken before the new tables: the job of this upgrade names it.
  job=$(k -n odin-north get jobs -o name | grep -- '-upgrade-backup-' | tail -n 1)
  backup=$(k -n odin-north logs "$job" | grep -o 'backup/[^ "]*\.sqlite' | tail -n 1)
  [ -n "$backup" ] || stop "the job $job names no backup"
  back
  say "after finish the old release refuses to start"
  upgrade --set release="$NEXT"
  if h rollback north 1 -n odin-north --force-conflicts --timeout 5m --wait; then stop "the old release started after finish"; fi
  for pod in $(k -n odin-north get pods -o name); do k -n odin-north logs "$pod" --all-containers 2> /dev/null || true; done |
    grep -q 'version.refused' || stop "the rollback failed, but no program says version.refused"
  say "the way back: restore with the backup of the upgrade, then the old release"
  k -n odin-north scale deployment --all --replicas=0
  tenant=$(sed -n 's/^tenantID: *//p' "$charts/proof/local-north.yaml")
  restore "$tenant/odin/$backup"
  # The cache still names the new release.
  valkey=$(k -n odin-stores get pods -o name | grep valkey | head -n 1)
  echo "$c" | k -n odin-stores exec -i "$valkey" -- sh -c 'read -r p; REDISCLI_AUTH=$p redis-cli -c --user north DEL north:odin:install'
  back
else
  echo "local: NEXT is not set: the same release with another value; the versions of odin upgrade are not walked"
  k -n odin-north exec north-rqlite-0 -c keeper -- sh -c \
    'printf "user = \"odin:%s\"\n" "$RQLITE_PASSWORD" | curl -sf -K - http://127.0.0.1:4001/db/backup' > "$T/backup.sqlite"
  say "upgrade, and back by helm rollback"
  upgrade --set logLevel=debug
  back
  say "restore with a backup"
  restore - < "$T/backup.sqlite"
  ready
  [ "$(installed)" = "$first" ] || stop "after restore the installation says $(installed), before it $first"
  reaches "restored"
fi

say "a full stop of rqlite"
before=$(query "SELECT version, state FROM odin_install")
[ -n "$before" ] || stop "nothing to compare: rqlite does not say what is installed"
if [ "${DISK:-}" = yes ]; then
  # What no copy has: the next one comes in a day.
  # shellcheck disable=SC2016 # the shell of the pod fills it in
  k -n odin-north exec north-rqlite-0 -c keeper -- sh -c 'printf "user = \"odin:%s\"\n" "$RQLITE_PASSWORD" |
    curl -sf -K - -H "Content-Type: application/json" -d "[\"CREATE TABLE proof_disk (v)\", \"INSERT INTO proof_disk VALUES (7)\"]" "http://127.0.0.1:4001/db/execute"' > /dev/null
else
  # Time for a copy of the latest change.
  sleep 90
fi
# shellcheck disable=SC2046
k -n odin-north delete pod $(for pod in $nodes; do echo "north-rqlite-$pod"; done) --wait
ready
after=$(query "SELECT version, state FROM odin_install")
[ "$before" = "$after" ] || stop "before the stop $before, after it $after"
if [ "${DISK:-}" = yes ]; then
  [ "$(query 'SELECT v FROM proof_disk')" = '[[7]]' ] || stop "the volume did not keep what was written after the newest copy"
  k -n odin-north exec north-rqlite-0 -c keeper -- touch /tmp/keeper/wake
  tries=0
  until k -n odin-north logs north-rqlite-0 -c keeper | grep 'kept rqlite/'; do
    tries=$((tries + 1))
    [ "$tries" -lt 30 ] || stop "the keeper made no copy when it was asked"
    sleep 2
  done
else
  for pod in $nodes; do k -n odin-north logs "north-rqlite-$pod" -c keeper; done | grep 'the database is open: loaded' || stop "no keeper says that it loaded a copy"
fi
reaches "after the full stop"

if [ "${DISK:-}" = yes ]; then
  # write <statements as JSON>
  write() {
    # shellcheck disable=SC2016 # the shell of the pod fills it in
    answer=$(k -n odin-north exec north-rqlite-0 -c keeper -- sh -c 'printf "user = \"odin:%s\"\n" "$RQLITE_PASSWORD" |
      curl -sf -K - -H "Content-Type: application/json" -d "$1" "http://127.0.0.1:4001/db/execute"' write "$1")
    case $answer in *'"error"'*) stop "rqlite refuses $1: $answer" ;; esac
  }
  copies_made() { k -n odin-north logs north-rqlite-0 -c keeper | grep -c 'kept rqlite/' || true; }
  # The database stops, its volume goes, and it starts again.
  lose_volume() {
    k -n odin-north scale statefulset north-rqlite --replicas=0
    k -n odin-north wait --for=delete pod/north-rqlite-0 --timeout 5m
    k -n odin-north delete pvc data-north-rqlite-0 --timeout 5m
    k -n odin-north scale statefulset north-rqlite --replicas=1
  }
  is_ready() { k -n odin-north get pod north-rqlite-0 -o 'jsonpath={.status.conditions[?(@.type=="Ready")].status}'; }
  # stays_closed <reason>: the pod says the reason, and for half a minute it is not ready.
  stays_closed() {
    tries=0
    until why=$(k -n odin-north exec north-rqlite-0 -c keeper -- sh /scripts/ready.sh 2>&1); echo "$why" | grep -q "$1"; do
      tries=$((tries + 1))
      [ "$tries" -lt 100 ] || stop "the pod does not say \"$1\": $why"
      sleep 3
    done
    for _ in 1 2 3 4 5 6; do
      [ "$(is_ready)" = False ] || stop "the pod is ready, although it says: $why"
      sleep 5
    done
    echo "local: not ready: $(echo "$why" | grep "$1")"
  }

  say "the volume is lost: the copy of the day comes back"
  upgrade --set rqlite.expectData=true
  write '["CREATE TABLE proof_lost (v)", "INSERT INTO proof_lost VALUES (1)"]'
  had=$(copies_made)
  k -n odin-north exec north-rqlite-0 -c keeper -- touch /tmp/keeper/wake
  tries=0
  until [ "$(copies_made)" -gt "$had" ]; do
    tries=$((tries + 1))
    [ "$tries" -lt 30 ] || stop "the keeper made no copy of the day"
    sleep 2
  done
  write '["INSERT INTO proof_lost VALUES (2)"]'
  # The store of the copies is held back, so that the time before the copy is loaded can be seen.
  k -n odin-stores scale statefulset stores-object-store --replicas=0
  k -n odin-stores wait --for=delete pod/stores-object-store-0 --timeout 5m
  lose_volume
  stays_closed "the object store answers"
  k -n odin-stores scale statefulset stores-object-store --replicas=1
  k -n odin-stores rollout status statefulset/stores-object-store --timeout 10m
  ready
  # A pod is ready only while the database is open, so the first time it opened must be by loading a copy.
  opened=$(k -n odin-north logs north-rqlite-0 -c keeper | grep 'the database is open: ' | head -n 1)
  case $opened in *'the database is open: loaded rqlite/'*) echo "$opened" ;; *) stop "the database did not open by loading a copy: '$opened'" ;; esac
  got=$(query 'SELECT v FROM proof_lost')
  [ "$got" = '[[1]]' ] || stop "after the lost volume the table holds '$got', not what the copy of the day has: [[1]]"
  [ "$(query "SELECT version, state FROM odin_install")" = "$before" ] || stop "the installation is not as it was: $before"
  reaches "the copy of the day is loaded"

  say "the volume is lost and the store holds no copy: not ready"
  # Everything of this installation in the bucket goes, also the mark that data is expected: only expectData is left.
  k -n odin-north exec -i north-rqlite-0 -c keeper -- sh -eu <<'END'
printf 'user = "%s:%s"\n' "$S3_ACCESS_KEY" "$S3_SECRET_KEY" > /tmp/proof-s3
s3() { curl -sSf -K /tmp/proof-s3 --aws-sigv4 "aws:amz:$S3_REGION:s3" "$@"; }
list() { s3 "$S3_ENDPOINT/$S3_BUCKET/?list-type=2&prefix=$(echo "$PREFIX/" | sed 's|/|%2F|g')"; }
list | grep -o '<Key>[^<]*' | cut -c6- | while read -r key; do s3 -X DELETE "$S3_ENDPOINT/$S3_BUCKET/$key"; done
left=$(list)
rm /tmp/proof-s3
case $left in *'<Key>'*) echo "objects are left" >&2; exit 1 ;; *'<ListBucketResult'*) ;; *) exit 1 ;; esac
END
  lose_volume
  stays_closed "no whole copy, although one is expected"
fi
say "all of it passed"
