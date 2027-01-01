#!/bin/sh
# The proxy that holds the guest's keys, with the nginx of this computer and an installation that answers everything: what it lets
# through, with which key, and that a stream stays one. Needs helm, yq, nginx, python3, curl, openssl: tests/guest-proxy.sh <values>
set -u
chart=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/odin-guest.XXXXXX)
failed=0
ok() { echo "ok: $*"; }
no() { echo "FAILED: $*"; failed=$((failed + 1)); }
# is <wanted> <got> <what>
is() { [ "$1" = "$2" ] && ok "$3" || no "$3: $2, not $1"; }
# until_ok <command ...>: waits up to 10 seconds for it
until_ok() {
  n=0
  until "$@" > /dev/null 2>&1; do n=$((n + 1)); [ "$n" -lt 100 ] || return 1; sleep 0.1; done
}
sh "$chart/../proof/certs.sh" "$T/certs" north || no "no certificates"
touch "$T/seen" "$T/known"
mkdir -p "$T/keys/service" "$T/keys/saga" "$T/plain-keys/service"
printf 'odk_service-one\n' > "$T/keys/service/key"
printf 'odk_saga-one' > "$T/keys/saga/key"
cp "$T/keys/service/key" "$T/plain-keys/service/key"
printf 'nameserver 127.0.0.1\nsearch north.svc.cluster.local svc.cluster.local cluster.local\n' > "$T/resolv.conf"
python3 -I "$chart/tests/dns.py" 14883 "$T/known" & dns=$!
python3 -I "$chart/tests/guest-proxy.py" 14889 "$T/certs/north.crt" "$T/certs/north.key" "$T" & installation=$!
# proxy <folder> <port> <host of the installation> <keys> <more values>: starts the proxy as the chart renders it
proxy() {
  mkdir "$T/$1"
  helm template north "$chart" -f "$values" --set "baseURL=https://$3:14889" \
    --set guests.piRoam.enabled=true,guests.piRoam.host=roam.example.org,guests.piRoam.image=x:1,guests.piRoam.keySecretName=k \
    --set 'guests.piRoam.models[0].id=m' $5 -s templates/guests.yaml |
    yq -r 'select(.metadata.name == "north-pi-roam-proxy") | .data."nginx.conf"' |
    sed -e "s/127.0.0.1:8181/127.0.0.1:$2/" -e "s|/tmp/|$T/$1/|g" -e "s|/etc/ssl/certs/ca-certificates.crt|$T/certs/ca.crt|" > "$T/$1/in.conf"
  CONF="$T/$1/in.conf" OUT="$T/$1/nginx.conf" RESOLV="$T/resolv.conf" RESOLVER=127.0.0.1:14883 \
    KEYS="$T/$4" MAPS="$T/$1/keys.conf" EVERY=1 exec sh "$chart/files/keys.sh" 2> "$T/$1/log"
}
values=$1
proxy main 14880 north-entry.odin-north.svc keys "--set products.saga.enabled=true,guests.piRoam.sagaKeySecretName=s" & main=$!
# No Saga key, and a name that the certificate does not hold.
proxy other 14881 other-entry.odin-north.svc plain-keys "" & other=$!
trap 'kill $dns $installation $main $other 2>/dev/null' EXIT
at=http://127.0.0.1:14880
until_ok curl -sf "$at/healthz" && until_ok curl -sf http://127.0.0.1:14881/healthz && ok "the proxies are up" ||
  { no "a proxy did not start: $(cat "$T/main/log" "$T/other/log")"; exit 1; }
status() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 --path-as-is "$@"; }
seen() { wc -l < "$T/seen" | tr -d ' '; }
# last <filter>: of the last request the installation got
last() { tail -n 1 "$T/seen" | yq -p=json -r "$1"; }
authorization='[.headers[] | select(.[0] == "authorization") | .[1]] | join(",")'

is 200 "$(status "$at/heimdall/v1/users?limit=200")" "the users are read"
is "Bearer odk_service-one" "$(last "$authorization")" "with the key of the service"
is "/heimdall/v1/users?limit=200" "$(last .path)" "at their address"
is 200 "$(status "$at/heimdall/v1/users?limit=200&cursor=a%2Fb%3D")" "the next page of the users is read"
is "/heimdall/v1/users?limit=200&cursor=a%2Fb%3D" "$(last .path)" "with its cursor as it came"
is 200 "$(status -H 'Authorization: Bearer mine' -H 'X-Api-Key: mine' -H 'Cookie: a=mine' -H 'Odin-User: usr_mine' -H 'X-Forwarded-For: 192.0.2.1' "$at/heimdall/v1/groups")" "the groups are read"
is "Bearer odk_service-one" "$(last "$authorization")" "the caller's own authorization is replaced"
case $(last '.headers | @json') in
  *mine* | *192.0.2.1*) no "a header of the caller's came through: $(last '.headers | @json')" ;;
  *) ok "no other credential, user or address of the caller's comes through" ;;
esac
is 200 "$(status -H 'Content-Type: application/json' -H 'Authorization: Bearer mine' -d '{"spans":[]}' "$at/saga/v1/spans")" "spans are taken"
is 'Bearer odk_saga-one {"spans":[]} application/json' "$(last "$authorization") $(last .body) $(last '.headers[] | select(.[0] == "content-type") | .[1]')" "with the key of Saga, as they came"

before=$(seen)
curl -sN --max-time 30 -H 'Content-Type: application/json' -H 'Authorization: Bearer mine' -d '{"stream":true}' "$at/huginn/v1/chat/completions?a=b" > "$T/stream" & call=$!
until_ok grep -q 'data: one' "$T/stream" && ! grep -q 'data: two' "$T/stream" && ok "the first part of an answer comes while the rest is not there" || no "the stream is held back"
touch "$T/go"
wait $call
is "data: one data: two" "$(grep data "$T/stream" | tr '\n' ' ' | sed 's/ $//')" "the whole answer comes"
is '1 POST /huginn/v1/chat/completions Bearer odk_service-one {"stream":true}' "$(($(seen) - before)) $(last .method) $(last .path) $(last "$authorization") $(last .body)" "a model call has the key of the service, and no query"

# Refused here: the installation never sees them.
before=$(seen)
refused() {
  want=$1
  shift
  is "$want" "$(status "$@")" "refused: $*"
}
for method in GET PUT DELETE OPTIONS; do refused 405 -X "$method" "$at/huginn/v1/chat/completions"; done
for method in POST PATCH DELETE; do refused 405 -X "$method" "$at/heimdall/v1/users?limit=1"; done
refused 405 -I "$at/heimdall/v1/groups"
refused 405 -X POST "$at/heimdall/v1/groups"
refused 405 "$at/saga/v1/spans"
for path in / /huginn/v1/models /huginn/v1/responses /huginn/v1/messages /huginn/v1/embeddings /huginn/v1/admin/keys /huginn/v1/usage \
  /huginn/v1/chat/completions/ /huginn/v1/chat/completions/../../admin/keys /huginn/v1/chat/completions/%2e%2e/%2e%2e/usage \
  /heimdall/v1/users '/heimdall/v1/users?limit=1&status=deleted' '/heimdall/v1/users?status=deleted' /heimdall/v1/users/usr_1 \
  /heimdall/v1/groups/grp_1 /heimdall/v1/keys /heimdall/token /saga/v1/traces /saga/v1/scores /muninn/v1/spaces /odin/v1/settings; do
  refused 404 "$at$path"
done
refused 404 -X POST http://127.0.0.1:14881/saga/v1/spans
is 502 "$(status http://127.0.0.1:14881/heimdall/v1/groups)" "no key goes to a host whose certificate does not hold its name"
is "$before" "$(seen)" "none of these reached the installation"

printf 'odk_service-two' > "$T/keys/service/key"
fresh() { [ "$(status "$at/heimdall/v1/groups")" = 200 ] && [ "$(last "$authorization")" = "Bearer odk_service-two" ]; }
until_ok fresh && ok "a replaced key is taken without a new pod" || no "the old key is still sent"
printf 'odk bad; $key' > "$T/keys/service/key"
until_ok grep -q 'the key service is empty or holds a character' "$T/main/log" && until_ok fresh && ok "a key that is none is named, and the last good one stays" || no "a bad key: $(cat "$T/main/log")"
if grep -qE 'odk|mine|Bearer' "$T/main/log" "$T/other/log"; then no "the log holds a credential"; else ok "the logs hold no credential"; fi
echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
