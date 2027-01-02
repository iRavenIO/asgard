#!/bin/sh
# What only the render shows. Needs helm, yq, python3 and a file of values: tests/render.sh <values>
set -eu
chart=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/odin-render.XXXXXX)
helm template north "$chart" -f "$1" | yq -o=json -I=0 'select(. != null)' > "$T/install"
helm template north "$chart" -f "$1" --is-upgrade | yq -o=json -I=0 'select(. != null)' > "$T/upgrade"
helm template north "$chart" -f "$1" --is-upgrade --set monitoring.enabled=true | yq -o=json -I=0 'select(. != null)' > "$T/alerts"
helm template north "$chart" -f "$1" --set upgrade.hooks=always | yq -o=json -I=0 'select(. != null)' > "$T/argo"
on_disk="--set rqlite.nodes=1,rqlite.storage.size=2Gi,rqlite.storage.className=local"
helm template north "$chart" -f "$1" $on_disk --set rqlite.backupEvery=24h,rqlite.backupAt=08:09,stores.queue.size=small,monitoring.enabled=true | yq -o=json -I=0 'select(. != null)' > "$T/disk"
helm template north "$chart" -f "$1" --set signInProvidersSecretName=ways,toolClientsSecretName=tools | yq -o=json -I=0 'select(. != null)' > "$T/ways"
helm template north "$chart" -f "$1" --set 'documents[0].name=example.policy,documents[0].label=Rules,userAttributes[0].name=desk,userAttributes[0].label=Desk,userAttributes[0].type=boolean,appClients[0].id=cli_example_app,appClients[0].name=Example,appClients[0].redirect_uris[0]=org.example.app:/callback,appClients[0].direct_signin=true,appClients[0].own_app=true' | yq -o=json -I=0 'select(. != null)' > "$T/documents"
helm template north "$chart" -f "$1" --set 'quota.enabled=true,quota.hard.pods=50,quota.limitRange.limits[0].type=Container' | yq -o=json -I=0 'select(. != null)' > "$T/quota"
# A guest: Pi Roam beside the installation.
guest="guests.piRoam.enabled=true,guests.piRoam.host=roam.example.org,guests.piRoam.image=registry.example.org/iraven/pi-roam:1.12.0,guests.piRoam.keySecretName=roam-key"
helm template north "$chart" -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' | yq -o=json -I=0 'select(. != null)' > "$T/guest"
helm template north "$chart" -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' \
  --set guests.piRoam.sagaKeySecretName=roam-saga-key -s templates/guests.yaml | yq -o=json -I=0 'select(. != null)' > "$T/saga-guest"
helm template north "$chart" -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' \
  --set guests.piRoam.muninn=true,products.muninn.enabled=true | yq -o=json -I=0 'select(. != null)' > "$T/muninn-guest"
helm template north "$chart" -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' \
  --set guests.piRoam.deviceAccess=members,guests.piRoam.plugins='{dir:/opt/one,dir:/opt/two}' \
  --set-json 'guests.piRoam.models[0].cost={"input":0.1,"output":0.5,"cacheRead":0.01,"cacheWrite":0.125,"tiers":[{"inputTokensAbove":100000,"input":0.5,"output":2.5,"cacheRead":0.05,"cacheWrite":0.625}]}' -s templates/guests.yaml | yq -o=json -I=0 'select(. != null)' > "$T/members-guest"
if helm template north "$chart" -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' --set networkPolicy.enabled=false -s templates/guests.yaml | grep -q 'kind: NetworkPolicy'; then
  echo "FAILED: the guest has a network policy without network policies"; exit 1
else
  echo "ok: without network policies the guest has none"
fi
# refused <words> <arguments ...>
refused() {
  words=$1
  shift
  if helm template north "$chart" "$@" > "$T/refused" 2>&1; then echo "FAILED: not refused: $words"; exit 1; fi
  grep -q "$words" "$T/refused" && echo "ok: refused: $words" || { echo "FAILED: other words than: $words"; cat "$T/refused"; exit 1; }
}
refused 'rqlite.storage.size is needed' -f "$1" --set rqlite.nodes=1
refused 'rqlite.backupEvery is more than 5 minutes' -f "$1" --set rqlite.backupEvery=24h
refused 'rqlite.backupEvery is more than 5 minutes' -f "$1" --set rqlite.backupEvery=24h,rqlite.storage.size=2Gi
refused 'rqlite.backupAt is the hour of a daily copy' -f "$1" $on_disk --set rqlite.backupAt=03:00
refused 'backupAt' -f "$1" $on_disk --set rqlite.backupEvery=24h,rqlite.backupAt=3am
refused 'such as 1m or 24h' -f "$1" $on_disk --set rqlite.backupEvery=1d
refused 'documents' -f "$1" --set 'documents[0].name=Policy,documents[0].label=Rules'
# The guest with one value left out or wrong: the chart says which.
refused 'plugins' -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' --set 'guests.piRoam.plugins[0]=7'
refused 'guests.piRoam.host is needed' -f "$1" --set "$guest" --set guests.piRoam.host= --set 'guests.piRoam.models[0].id=claude-sonnet-4-6'
refused 'guests.piRoam.host is the installation' -f "$1" --set "$guest" --set guests.piRoam.host=north-entry.odin-north.svc --set 'guests.piRoam.models[0].id=claude-sonnet-4-6'
refused 'guests.piRoam.image is needed' -f "$1" --set "$guest" --set guests.piRoam.image= --set 'guests.piRoam.models[0].id=claude-sonnet-4-6'
refused 'guests.piRoam.keySecretName is needed' -f "$1" --set "$guest" --set guests.piRoam.keySecretName= --set 'guests.piRoam.models[0].id=claude-sonnet-4-6'
refused 'guests.piRoam.models is needed' -f "$1" --set "$guest"
refused 'sagaKeySecretName needs Saga enabled' -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' \
  --set guests.piRoam.sagaKeySecretName=roam-saga-key,products.saga.enabled=false
refused 'guests.piRoam.muninn needs Muninn enabled' -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' \
  --set guests.piRoam.muninn=true,products.muninn.enabled=false
for wrong in everyone Owner '' null; do
  refused 'deviceAccess' -f "$1" --set "$guest" --set 'guests.piRoam.models[0].id=claude-sonnet-4-6' --set "guests.piRoam.deviceAccess=$wrong"
done
with_setup() {
  helm template north "$chart" "$@" --set setup.enabled=true,setup.owner.email=a@b.example,setup.secretName=s,setup.keyServiceWarningRead=true \
    --set 'setup.settings.odin\.brand\.name=N,setup.settings.saga\.capture=facts'
}
with_setup -f "$1" | yq -o=json -I=0 'select(. != null)' > "$T/setup"
# Setup that has not ended can be run again on an upgrade.
with_setup -f "$1" --is-upgrade --set setup.again=true -s templates/setup.yaml > "$T/again" 2>&1 || true
grep -q '^kind: Job' "$T/again" && echo "ok: setup runs again when asked" || { echo "FAILED: setup cannot run again"; exit 1; }
# The warning about a false caller's address comes whenever network policies are off, and names what closes it. NOTES.txt
# shows in an install, not in a template; this one asks no cluster.
words="write a false caller's address"
for case in true,false,1 true,true,0 false,false,1 false,true,0; do
  IFS=, read -r proxy policies want <<END
$case
END
  KUBECONFIG=/dev/null helm install north "$chart" -f "$1" --dry-run=client \
    --set "entry.behindProxy=$proxy,networkPolicy.enabled=$policies,entry.from[0].ipBlock.cidr=192.0.2.0/24" > "$T/notes"
  got=$(sed -n '/^NOTES:/,$p' "$T/notes" | grep -c "$words" || true)
  [ "$got" = "$want" ] && echo "ok: the warning with behindProxy $proxy, network policies $policies: $want" ||
    { echo "FAILED: the warning with behindProxy $proxy, network policies $policies: $got, not $want"; exit 1; }
  [ "$want" = 0 ] && continue
  for name in networkPolicy.enabled entry.from; do
    sed -n '/^NOTES:/,$p' "$T/notes" | grep -A2 "$words" | grep -qF "$name" ||
      { echo "FAILED: the warning does not name $name"; exit 1; }
  done
done
python3 -I "$chart/tests/render.py" "$T"
