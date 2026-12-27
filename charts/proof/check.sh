#!/bin/sh
# What the proof needs, shown without a cluster: the stores let the namespaces of the installations in, and the entry serves
# https with a certificate of the proof's authority. Needs helm, nginx, openssl, curl, yq.
set -u
charts=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/odin-proof.XXXXXX)
failed=0
ok() { echo "ok: $*"; }
no() { echo "FAILED: $*"; failed=$((failed + 1)); }
let=$(helm template stores "$charts/stores" -n odin-stores -f "$charts/proof/stores.yaml" |
  yq -r 'select(.kind == "NetworkPolicy") | .spec.ingress[].from[].namespaceSelector.matchExpressions[].values[]' | grep -v '^---' | sort -u | tr '\n' ' ')
[ "$let" = "odin-north odin-south " ] && ok "the stores let in $let" || no "the stores let in: $let"
sh "$charts/proof/certs.sh" "$T/certs" north || no "no certificates"
helm template north "$charts/odin" -n odin-north -f "$charts/proof/north.yaml" -s templates/entry.yaml |
  awk '/^  nginx.conf: \|/ { on = 1; next } on && /^  [a-z]/ { exit } on { sub(/^    /, ""); print }' |
  sed -e 's/listen 8080/listen 127.0.0.1:14990/' -e 's/listen 8081;/listen 127.0.0.1:14991;/' -e "s|/tmp/|$T/|g" \
    -e "s|/etc/tls/tls.crt|$T/certs/north.crt|" -e "s|/etc/tls/tls.key|$T/certs/north.key|" -e 's|//north-[a-z-]*:8080|//127.0.0.1:14999|' > "$T/nginx.conf"
nginx -c "$T/nginx.conf" -e /dev/stderr -g 'daemon off;' 2> "$T/nginx.log" & entry=$!
trap 'kill $entry 2>/dev/null' EXIT
sleep 1
host=north-entry.odin-north.svc
code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "$T/certs/ca.crt" --resolve "$host:14990:127.0.0.1" "https://$host:14990/heimdall/nothing")
[ "$code" = 404 ] && ok "https with the certificate of the proof" || no "https: $code"
grep -q "^baseURL: https://$host:8443\$" "$charts/proof/north.yaml" && ok "the base address is https" || no "base address"
for name in north south; do
  helm template "$name" "$charts/odin" -n "odin-$name" -f "$charts/proof/$name.yaml" > /dev/null 2> "$T/render.log" || no "does not render: $name: $(cat "$T/render.log")"
done
south=$(helm template south "$charts/odin" -n odin-south -f "$charts/proof/south.yaml" |
  yq -r 'select(.kind == "Deployment") | .metadata.labels."app.kubernetes.io/name"' | grep -v '^---' | sed 's/-.*//' | sort -u | tr '\n' ' ')
[ "$south" = "draupnir entry heimdall odin " ] && ok "south is Heimdall, Odin and Draupnir" || no "south: $south"
# The proof on this computer (local.sh) refuses every other cluster before it does anything, names its context in every
# command, and stays below 5 GiB.
mkdir "$T/bin"
printf '#!/bin/sh\necho another-cluster\n' > "$T/bin/kubectl"
printf '#!/bin/sh\ntouch %s/kind-was-called\n' "$T" > "$T/bin/kind"
chmod +x "$T/bin/kubectl" "$T/bin/kind"
if PATH="$T/bin:$PATH" REGISTRY=x sh "$charts/proof/local.sh" > "$T/local.log" 2>&1 || [ -e "$T/kind-was-called" ] ||
  ! grep -q 'the current context is another-cluster' "$T/local.log"; then no "local.sh runs beside another context"; else ok "local.sh refuses another context"; fi
if grep -vE '^ *#' "$charts/proof/local.sh" | grep -E '(^|[;&|(] *)(kubectl|helm) ' |
  grep -vE 'kubectl config current-context|kubectl --context "\$CONTEXT"|helm --kube-context "\$CONTEXT"|helm template' | grep -q .; then
  no "a command without the context"
else ok "every command names its context"; fi
{
  helm template stores "$charts/stores" -n odin-stores -f "$charts/proof/local-stores.yaml"
  helm template north "$charts/odin" -n odin-north -f "$charts/proof/local-north.yaml"
} | yq -o=json -I=0 'select(. != null)' | python3 -I -c '
import json, sys
def mib(v): return float(v[:-2]) * (1024 if v.endswith("Gi") else 1)
running, job = 0, 0
for line in sys.stdin:
    o = json.loads(line)
    if o["kind"] not in ("Deployment", "StatefulSet", "Job"):
        continue
    spec = o["spec"]["template"]["spec"]
    one = sum(mib(c["resources"]["limits"]["memory"]) for c in spec["containers"])
    if o["kind"] == "Job":
        job = max(job, one)
    else:
        running += one * o["spec"].get("replicas", 1)
print(f"memory limits: {running:.0f}Mi running, {job:.0f}Mi the largest job")
sys.exit(running + job > 5 * 1024)' && ok "below 5 GiB" || no "more than 5 GiB"
echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
