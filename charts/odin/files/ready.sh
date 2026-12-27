# Ready: this node has the database, and the database is open. Where it is not, it says why, and Kubernetes shows that
# with the pod. Needs: RQLITE_PASSWORD, WORK (the folder of the keeper).
set -u
ask() {
  printf 'user = "odin:%s"\n' "$RQLITE_PASSWORD" | curl -sf --max-time 4 -K - "http://${SELF:-127.0.0.1:4001}/db/query?level=none&q=$1"
}
ask 'SELECT%20open%20FROM%20chart_gate' | grep -q '"values":\[\[1\]\]' && exit 0
why=$(cat "${WORK:-/nowhere}/why" 2> /dev/null) || why=
[ -n "$why" ] || why=$(ask 'SELECT%20how%20FROM%20chart_gate' | sed -n 's/.*"values":\[\["\(.*\)"\]\].*/\1/p')
echo "the database is not open: ${why:-the keeper of the node that leads says why}"
exit 1
