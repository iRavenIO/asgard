#!/bin/sh
# Puts the repositories of the products beside this one, for the names and the routes:
#   charts/tests/products.sh [main]
# Each at its commit in charts/products.txt, or with "main" at the newest. A folder that is there already is left as it is.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
grep -v '^#' "$root/charts/products.txt" | while read -r name commit; do
  folder=$root/../$name
  [ ! -e "$folder" ] || { echo "$folder is there already"; exit 1; }
  git init -q "$folder"
  git -C "$folder" fetch -q --depth 1 "https://github.com/iRavenIO/$name" "${1:-$commit}"
  git -C "$folder" checkout -q FETCH_HEAD
  echo "$name $(git -C "$folder" rev-parse HEAD)"
done
