#!/bin/sh
# Makes for each installation a transit engine at <name>-transit with its keys, a sign-in method at <name>-kubernetes, and one
# role and one policy for each product. Safe to run again. The sign-in method of a name that is off the list is removed, and
# with it every token it gave; its keys stay.
# Needs: ENDPOINT, INSTALLATIONS (<name>=<namespace> ...), KUBERNETES_HOST, and either /admin/key-service-token or ROLE with
# the service account's token in /var/run/secrets/key-service/token. With OUTSIDE=yes the key service runs outside this cluster:
# it then asks the cluster about an account with that account's own token, and trusts the certificate in
# /var/run/secrets/key-service/ca.crt.
set -eu
umask 077
work=$(mktemp -d)
: > "$work/auth"

# call <method> <path> [body] prints the status; the answer is in $work/answer.
call() {
  method=$1 path=$2 body=${3:-}
  set -- -s -o "$work/answer" -w '%{http_code}' --max-time 30 -H "@$work/auth" -X "$method"
  if [ -n "$body" ]; then
    printf '%s' "$body" > "$work/body"
    set -- "$@" -H 'Content-Type: application/json' --data-binary "@$work/body"
  fi
  curl "$@" "$ENDPOINT/v1/$path" || true
}
need() {
  what=$1 status=$2
  case $status in 2??) ;; *) echo "key service: $what: status $status $(grep -o '"errors":.*' "$work/answer")"; exit 1 ;; esac
}

tries=0
until [ "$(call GET sys/health)" = 200 ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 100 ]; then echo "key service: not ready"; exit 1; fi
  sleep 3
done
if [ -n "${ROLE:-}" ]; then
  login="{\"role\":\"$ROLE\",\"jwt\":\"$(cat /var/run/secrets/key-service/token)\"}"
  need "signing in" "$(call POST auth/odin-stores/login "$login")"
  token=$(grep -oE '"client_token": *"[^"]+"' "$work/answer" | cut -d '"' -f 4)
else
  token=$(cat /admin/key-service-token)
fi
printf 'X-Vault-Token: %s\n' "$token" > "$work/auth"

need "the list of engines" "$(call GET sys/mounts)"
cp "$work/answer" "$work/mounts"
need "the list of sign-in methods" "$(call GET sys/auth)"
cp "$work/answer" "$work/methods"

# One policy for each product. A product seals and opens with its own keys. Its settings it can only open, because Odin seals
# them. Every product can seal an address for the mail service, and only Odin can open it.
rule() { rules="${rules}path \\\"$name-transit/$1/$2\\\" { capabilities = [\\\"update\\\"] }\\n"; }
own() { rule encrypt "$1"; rule decrypt "$1"; }
policy_of() {
  rules=
  case $1 in
    odin)
      own odin-odin-settings
      own odin-mail-address
      for other in heimdall huginn saga muninn; do rule encrypt "odin-$other-settings"; done
      return ;;
    heimdall) own odin-heimdall-secrets; own odin-heimdall-signing ;;
    huginn) own odin-huginn-providers ;;
    muninn) own odin-muninn-spaces ;;
  esac
  rule decrypt "odin-$1-settings"
  rule encrypt odin-mail-address
}

cluster="{\"kubernetes_host\":\"$KUBERNETES_HOST\"}"
if [ "${OUTSIDE:-no}" = yes ]; then
  certificate=$(awk '{ printf "%s\\n", $0 }' /var/run/secrets/key-service/ca.crt)
  cluster="{\"kubernetes_host\":\"$KUBERNETES_HOST\",\"disable_local_ca_jwt\":true,\"kubernetes_ca_cert\":\"$certificate\"}"
fi

for entry in $INSTALLATIONS; do
  name=${entry%%=*} namespace=${entry#*=}
  if ! grep -q "\"$name-transit/\"" "$work/mounts"; then
    need "the engine of $name" "$(call POST "sys/mounts/$name-transit" '{"type":"transit","description":"odin installation"}')"
  fi
  for key in odin-settings heimdall-settings huginn-settings saga-settings muninn-settings heimdall-secrets heimdall-signing \
    huginn-providers muninn-spaces mail-address; do
    if [ "$(call GET "$name-transit/keys/odin-$key")" != 200 ]; then
      need "the key odin-$key of $name" "$(call POST "$name-transit/keys/odin-$key" '{}')"
    fi
  done
  if ! grep -q "\"$name-kubernetes/\"" "$work/methods"; then
    need "the sign-in method of $name" "$(call POST "sys/auth/$name-kubernetes" '{"type":"kubernetes","description":"odin installation"}')"
  fi
  need "the settings of the sign-in method of $name" "$(call POST "auth/$name-kubernetes/config" "$cluster")"
  for product in odin heimdall huginn saga muninn; do
    policy_of "$product"
    policy="{\"policy\":\"$rules\"}"
    need "the policy $name-$product" "$(call PUT "sys/policies/acl/$name-$product" "$policy")"
    accounts="[\"$name-$product\",\"$name-$product-migrate\"]"
    role="{\"bound_service_account_names\":$accounts,\"bound_service_account_namespaces\":[\"$namespace\"]"
    role="$role,\"token_policies\":[\"$name-$product\"],\"token_no_default_policy\":true,\"token_ttl\":\"1h\"}"
    need "the role $product of $name" "$(call POST "auth/$name-kubernetes/role/$product" "$role")"
  done
  echo "key service: $name is ready"
done

# shellcheck disable=SC2020 # three characters, each to a new line
# The description marks the methods this job made, so that it never touches another.
tr ',{}' '\n\n\n' < "$work/methods" | awk -F '"' '
  $2 ~ /^[a-z][a-z0-9]*-kubernetes\/$/ { name = $2; sub(/-kubernetes\/$/, "", name) }
  $2 ~ /\/$/ && $2 !~ /-kubernetes\/$/ { name = "" }
  $2 == "description" && $4 == "odin installation" && name != "" { print name }' | sort -u > "$work/made"
while read -r name; do
  case " $INSTALLATIONS " in *" $name="*) continue ;; esac
  need "removing the sign-in method of $name" "$(call DELETE "sys/auth/$name-kubernetes")"
  echo "key service: $name is off the list and has no access; its keys stay"
done < "$work/made"
rm -rf "$work"
