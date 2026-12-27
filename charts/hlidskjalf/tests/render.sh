#!/bin/sh
# What this chart makes, without a cluster. Needs helm and python3 with PyYAML, or uv: tests/render.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
if python3 -c 'import yaml' 2>/dev/null; then exec python3 "$here/render.py"; fi
exec uv run --quiet --with pyyaml python "$here/render.py"
