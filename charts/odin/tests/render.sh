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
# Setup that has not ended can be run again on an upgrade.
helm template north "$chart" -f "$1" --is-upgrade --set setup.enabled=true,setup.again=true,setup.owner.email=a@b.example,setup.secretName=s,setup.keyServiceWarningRead=true \
  --set 'setup.settings.odin\.brand\.name=N,setup.settings.saga\.capture=facts' -s templates/setup.yaml > "$T/again" 2>&1 || true
grep -q '^kind: Job' "$T/again" && echo "ok: setup runs again when asked" || { echo "FAILED: setup cannot run again"; exit 1; }
python3 -I "$chart/tests/render.py" "$T"
