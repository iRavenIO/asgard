#!/bin/sh
# The files of `odin setup` below installations/ are what the chart makes of the values beside them. Needs helm and yq.
#   tests/installations.sh          compares
#   tests/installations.sh write    writes them anew
set -eu
chart=$(cd "$(dirname "$0")/.." && pwd)
for values in "$chart"/installations/*.yaml; do
  name=$(basename "$values" .yaml)
  made=$(helm template "$name" "$chart" -f "$values" -s templates/setup.yaml | yq 'select(.kind == "ConfigMap") | .data["setup.json"] | from_json' -o=json)
  if [ "${1:-}" = write ]; then
    printf '%s\n' "$made" > "$chart/installations/$name.setup.json"
  else
    [ "$made" = "$(cat "$chart/installations/$name.setup.json")" ] || { echo "FAILED: $name"; exit 1; }
    echo "ok: $name"
  fi
done
