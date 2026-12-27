#!/bin/sh
# The entry of an installation without Draupnir, with the nginx of this computer: it starts while the name of the front end
# is unknown, and asks again. Needs helm, nginx, python3, curl; the first argument is a file of values without Draupnir.
set -u
chart=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d /tmp/odin-entry.XXXXXX)
failed=0
ok() { echo "ok: $*"; }
no() { echo "FAILED: $*"; failed=$((failed + 1)); }
helm template north "$chart" -f "$1" --set products.draupnir.enabled=false \
  --set frontEnd.address=http://front.shop.svc:14892 -s templates/entry.yaml |
  awk '/^  nginx.conf: \|/ { on = 1; next } on && /^  [a-z]/ { exit } on { sub(/^    /, ""); print }' |
  sed -e 's/listen 8080;/listen 127.0.0.1:14890;/' -e 's/listen 8081;/listen 127.0.0.1:14891;/' -e "s|/tmp/|$T/|g" -e "s|//north-[a-z-]*:8080|//127.0.0.1:14899|" > "$T/in.conf"
# The services of the release exist before its pods; here they have no name, so they are one address.
printf 'nameserver 127.0.0.1\nsearch north.svc.cluster.local svc.cluster.local cluster.local\n' > "$T/resolv.conf"
python3 -I "$chart/tests/dns.py" 14893 "$T/known" & dns=$!
mkdir "$T/www" && echo front > "$T/www/signin"
(cd "$T/www" && exec python3 -I -m http.server 14892 --bind 127.0.0.1) > /dev/null 2>&1 & front=$!
CONF="$T/in.conf" OUT="$T/nginx.conf" RESOLV="$T/resolv.conf" RESOLVER=127.0.0.1:14893 sh "$chart/files/entry.sh" 2> "$T/nginx.log" & entry=$!
trap 'kill $dns $front $entry 2>/dev/null' EXIT
sleep 2
status() { curl -s -o "$T/answer" -w '%{http_code}' --max-time 10 "http://127.0.0.1:$1"; }
grep -q 'front.shop.svc.cluster.local:14892' "$T/nginx.conf" && ok "the name is written in full" || no "name"
[ "$(status 14891/healthz)" = 200 ] && ok "starts while the front end has no address" || no "did not start"
[ "$(status 14890/signin)" = 502 ] && ok "its paths answer 502 meanwhile" || no "expected 502"
touch "$T/known"
sleep 12
[ "$(status 14890/signin)" = 200 ] && grep -q front "$T/answer" && ok "asked again, and reached" || no "not asked again"
echo "failed: $failed; logs in $T"
[ "$failed" = 0 ]
