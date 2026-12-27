#!/bin/sh
# Packages the three charts of one release and pushes them. Needs helm, crane and yq (mikefarah, 4).
#   REGISTRY=registry.example.org/iraven CHARTS=oci://registry.example.org/charts charts/release.sh [--dry-run] <version>
# REGISTRY holds the images, $REGISTRY/odin-<part>:<version>. CHARTS is where the charts go. The registry configuration is
# already signed in. --dry-run does everything but the push. PLAIN_HTTP=yes is for a registry without TLS, for tests.
# It fails at once when an image is missing and never waits: only one workflow runs at a time, so waiting would hold up the
# very build it waits for. Nothing in git changes: the version and the digests are written into a copy.
set -eu
fail() { echo "release: $*" >&2; exit 1; }

dry=no version=
for word in "$@"; do
  case $word in
    --dry-run) dry=yes ;;
    -*) fail "unknown option $word" ;;
    *) [ -z "$version" ] || fail "one version, not two"; version=$word ;;
  esac
done
printf '%s\n' "$version" | grep -qxE '(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)' ||
  fail "the version is three numbers, X.Y.Z, without v or a suffix: '$version'"
registry=${REGISTRY:-} target=${CHARTS:-}
registry=${registry%/} target=${target%/}
[ -n "$registry" ] || fail "REGISTRY is not set"
case $target in oci://?*) ;; *) fail "CHARTS must be an address that begins with oci://" ;; esac
for tool in helm crane yq; do command -v "$tool" > /dev/null || fail "$tool is not here"; done

charts=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
trap 'exit 1' HUP INT TERM

# absent <file with the error>: the registry answered that there is no such thing. Any other error is no answer.
absent() { grep -qE 'MANIFEST_UNKNOWN|NAME_UNKNOWN|NOT_FOUND|404 Not Found' "$1"; }

# A version is pushed once.
for chart in stores odin hlidskjalf; do
  if crane digest "${target#oci://}/$chart:$version" > /dev/null 2> "$work/error"; then
    fail "the chart $chart $version is already in $target. If an earlier push ended half way, a person deletes what it left"
  fi
  absent "$work/error" || fail "cannot tell whether the chart $chart $version is there: $(cat "$work/error")"
done

# All seven images, for both processors. The digest is read once and everything after it speaks of that digest.
: > "$work/digests"
missing=
for part in heimdall odin huginn saga muninn console draupnir; do
  image=$registry/odin-$part
  if ! digest=$(crane digest "$image:$version" 2> "$work/error"); then
    absent "$work/error" || fail "cannot read $image:$version: $(cat "$work/error")"
    missing="$missing $image:$version"
    continue
  fi
  crane manifest "$image@$digest" > "$work/manifest" || fail "cannot read $image@$digest"
  for arch in amd64 arm64; do
    found=$(arch=$arch yq -p=json '[.manifests[]? | select(.platform.os == "linux" and .platform.architecture == strenv(arch))] | length' "$work/manifest")
    [ "$found" -gt 0 ] || missing="$missing $image:$version(linux/$arch)"
  done
  # The console is the part of Yggdrasil.
  product=$part
  [ "$part" != console ] || product=yggdrasil
  echo "$product $digest" >> "$work/digests"
  echo "release: $image:$version $digest"
done
[ -z "$missing" ] || fail "missing:$missing"

for chart in stores odin hlidskjalf; do
  cp -R "$charts/$chart" "$work/$chart"
  rm -rf "${work:?}/${chart:?}/tests"
  version=$version yq -i '.version = strenv(version) | .appVersion = strenv(version)' "$work/$chart/Chart.yaml"
done
for chart in odin hlidskjalf; do
  version=$version yq -i '.release = strenv(version)' "$work/$chart/values.yaml"
done
while read -r product digest; do
  product=$product digest=$digest yq -i '.images.digests[strenv(product)] = strenv(digest)' "$work/odin/values.yaml"
  version=$version product=$product digest=$digest \
    yq -i '.images.digests[strenv(version)][strenv(product)] = strenv(digest)' "$work/hlidskjalf/values.yaml"
done < "$work/digests"

# The examples beside the charts are the values for the check, with this release.
mkdir "$work/out"
for chart in stores odin hlidskjalf; do
  case $chart in
    stores) values=$charts/proof/stores.yaml ;;
    odin) values=$charts/odin/installations/north.yaml ;;
    hlidskjalf) values=$charts/hlidskjalf/examples/three.yaml ;;
  esac
  cp "$values" "$work/values.yaml"
  [ "$chart" = stores ] || version=$version yq -i '.release = strenv(version)' "$work/values.yaml"
  helm lint "$work/$chart" -f "$work/values.yaml" > "$work/lint" 2>&1 || { cat "$work/lint" >&2; fail "lint: $chart"; }
  helm package "$work/$chart" -d "$work/out" > /dev/null
  helm template north "$work/out/$chart-$version.tgz" -n "$chart" -f "$work/values.yaml" > "$work/$chart.rendered" ||
    fail "the package of $chart does not render"
done
while read -r product digest; do
  grep -q "@$digest" "$work/odin.rendered" || fail "the package of odin does not run the image of $product with its digest"
done < "$work/digests"

if [ "$dry" = yes ]; then
  echo "release: $version is ready; nothing was pushed (--dry-run)"
  exit 0
fi
# The chart that names the two others goes last.
for chart in stores odin hlidskjalf; do
  set -- "$work/out/$chart-$version.tgz" "$target"
  [ "${PLAIN_HTTP:-no}" != yes ] || set -- "$@" --plain-http
  helm push "$@" || fail "pushing $chart failed. What was pushed before it stays: a person deletes it before the next try"
done
echo "release: $version is in $target"
