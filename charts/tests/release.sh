#!/bin/sh
# Tests release.sh against a registry of its own on this computer. Needs helm, crane, yq, git: charts/tests/release.sh
set -eu
charts=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
failed=0
port=${PORT:-15099}
# No sign-in of this computer is needed or read.
export DOCKER_CONFIG="$T"
crane registry serve --address "127.0.0.1:$port" > "$T/registry.log" 2>&1 & registry=$!
trap 'kill $registry 2> /dev/null; rm -rf "${T:?}"' EXIT
export REGISTRY="localhost:$port/iraven" CHARTS="oci://localhost:$port/charts" PLAIN_HTTP=yes
tries=0
until crane catalog "localhost:$port" > /dev/null 2>&1; do
  tries=$((tries + 1))
  [ "$tries" -le 100 ] || { echo "FAILED: the registry does not answer"; crane catalog "localhost:$port"; exit 1; }
  sleep 0.2
done
ok() { echo "ok: $*"; }
no() { echo "FAILED: $*"; sed 's/^/  /' "$T/out"; failed=1; }
# refused <what> <words> <arguments ...>
refused() {
  what=$1 words=$2
  shift 2
  if "$charts/release.sh" "$@" > "$T/out" 2>&1; then no "$what: it went through"
  elif grep -qF -- "$words" "$T/out"; then ok "refused: $what"; else no "$what: other words"; fi
}
# image <part> <version> <processor ...>
image() {
  part=$1 version=$2
  shift 2
  members=
  mkdir -p "$T/layer"
  for arch in "$@"; do
    one=$REGISTRY/tmp-$part:$version-$arch
    echo "$part $version $arch" > "$T/layer/program"
    tar -cf "$T/layer.tar" -C "$T/layer" program
    crane append -f "$T/layer.tar" -t "$one" > /dev/null 2>&1
    crane mutate --set-platform "linux/$arch" "$one" -t "$one" > /dev/null 2>&1
    members="$members -m $one"
  done
  # shellcheck disable=SC2086 # a list of options
  crane index append $members -t "$REGISTRY/odin-$part:$version" > /dev/null 2>&1
}
before=$(git -C "$charts" status --porcelain)
for part in heimdall odin huginn saga muninn console; do image "$part" 0.5.2 amd64 arm64; done

for bad in v0.5.2 0.5 0.5.2-rc1 00.5.2 0.5.2.1 ''; do refused "the version '$bad'" "three numbers" "$bad"; done
refused "a missing image, by name" "missing: $REGISTRY/odin-draupnir:0.5.2" 0.5.2
image draupnir 0.5.2 amd64
refused "an image without arm64" "odin-draupnir:0.5.2(linux/arm64)" 0.5.2
image draupnir 0.5.2 amd64 arm64
(CHARTS=localhost/x; refused "a target that is no oci address" "oci://" 0.5.2; exit $failed) || failed=1
(REGISTRY=localhost:1/x; refused "a registry that does not answer is not a missing image" "cannot read" 0.5.2; exit $failed) || failed=1
(CHARTS=oci://localhost:1/x; refused "a registry of charts that does not answer" "cannot tell" 0.5.2; exit $failed) || failed=1

if "$charts/release.sh" --dry-run 0.5.2 > "$T/out" 2>&1 && grep -q "nothing was pushed" "$T/out"; then ok "a dry run"; else no "a dry run"; fi
if crane catalog "localhost:$port" | grep -q '^charts/'; then no "the dry run pushed something"; else ok "a dry run pushes nothing"; fi
if "$charts/release.sh" 0.5.2 > "$T/out" 2>&1; then ok "a release"; else no "a release"; fi
refused "the same version again" "already in" 0.5.2
if [ "$before" = "$(git -C "$charts" status --porcelain)" ]; then ok "nothing in git changed"; else no "git changed"; fi

# What a person gets.
for chart in stores odin hlidskjalf; do
  helm pull "$CHARTS/$chart" --version 0.5.2 --plain-http -d "$T" > /dev/null 2>&1
  helm show chart "$T/$chart-0.5.2.tgz" > "$T/out"
  if [ "$(yq '.version + " " + .appVersion' "$T/out")" = "0.5.2 0.5.2" ]; then ok "$chart has version and appVersion"; else no "$chart: versions"; fi
done
helm template north "$T/odin-0.5.2.tgz" -f "$charts/odin/installations/north.yaml" > "$T/out" 2>&1 || no "odin does not render"
for part in heimdall odin huginn saga muninn console draupnir; do
  digest=$(crane digest "$REGISTRY/odin-$part:0.5.2")
  if grep -qF "registry.example.org/iraven/odin-$part:0.5.2@$digest" "$T/out"; then ok "odin-$part runs by its digest"; else no "odin-$part has no digest"; fi
done
if helm template north "$T/odin-0.5.2.tgz" -f "$charts/odin/installations/north.yaml" --set release=0.6.0 > "$T/out" 2>&1; then no "the chart of 0.5.2 takes 0.6.0"
elif grep -q "this is the chart of release 0.5.2" "$T/out"; then ok "the chart of 0.5.2 refuses 0.6.0"; else no "other words"; fi
yq 'del(.release)' "$charts/hlidskjalf/examples/three.yaml" > "$T/three.yaml"
helm template hlidskjalf "$T/hlidskjalf-0.5.2.tgz" -n argocd -f "$T/three.yaml" > "$T/out" 2>&1 || no "hlidskjalf does not render"
if [ "$(yq -N 'select(.kind == "Application") | .spec.source.targetRevision' "$T/out" | sort -u)" = 0.5.2 ]; then ok "hlidskjalf takes the two charts of its release"; else no "other charts"; fi
yq -N 'select(.metadata.name == "odin-east") | .spec.source.helm.values' "$T/out" > "$T/east.yaml"
if helm template east "$T/odin-0.5.2.tgz" -f "$T/east.yaml" > "$T/out" 2>&1; then ok "the packages fit together"; else no "the packages do not fit together"; fi
exit $failed
