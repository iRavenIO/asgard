# Starts the entry. nginx asks for the address of a front end again and again only through a resolver of its own, which
# knows no search list: both are read from the pod here. Needs: nothing; CONF, OUT and RESOLV are for the tests.
set -eu
resolv=${RESOLV:-/etc/resolv.conf}
resolver=${RESOLVER:-$(awk '$1 == "nameserver" { printf "%s ", ($2 ~ /:/) ? "[" $2 "]" : $2 }' "$resolv")}
search=$(awk '$1 == "search" { print $2; exit }' "$resolv")
domain=$(awk '$1 == "search" { for (i = 2; i <= NF; i++) if ($i ~ /^svc\./) { sub(/^svc\./, "", $i); print $i; exit } }' "$resolv")
sed -e "s/@RESOLVER@/$resolver/" -e "s/@SEARCH@/$search/" -e "s/@DOMAIN@/${domain:-cluster.local}/" \
  "${CONF:-/etc/odin/nginx.conf}" > "${OUT:-/tmp/nginx.conf}"
exec nginx -c "${OUT:-/tmp/nginx.conf}" -e /dev/stderr -g 'daemon off;'
