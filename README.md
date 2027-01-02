# Asgard

The Helm charts that install Odin on Kubernetes.

Asgard is one part of Odin, a platform for one tenant that gives an application sign-in, a model gateway, traces, and each user's own encrypted data. What Odin does is on [odin.iraven.io](https://odin.iraven.io).

## Status

Early. The [releases](https://github.com/iRavenIO/asgard/releases) hold the packaged charts. Each image is a file on the release of its own product, for Intel and ARM. [Install](https://odin.iraven.io/docs/install/) shows how to take both into your own registry. Nobody outside iRaven has told us of an installation yet.

Three charts are here. [charts/hlidskjalf](charts/hlidskjalf/README.md) is the one a person installs: from one list it makes `charts/stores` (the stores that installations share) and one `charts/odin` for each installation, through Argo CD. They run seven installations today. What is missing, and what was never shown, stands in [charts/KNOWN-LIMITS.md](charts/KNOWN-LIMITS.md); what changed in each release in [docs/releases.md](docs/releases.md).

## Release

    REGISTRY=registry.example.org/iraven CHARTS=oci://registry.example.org/charts charts/release.sh 0.6.2

It packages the three charts with the version, the release and the digests of the seven images, and pushes them. It fails at once
when an image is missing. `--dry-run` pushes nothing. So the tag of this repository comes last, after all images are there. A
packaged `charts/odin` installs its own release only. Test: `charts/tests/release.sh`, which runs a registry of its own.

## Test

    make test

It renders and checks the charts without a cluster. It needs `helm`, `yq`, `crane`, `nginx`, `openssl`, `python3` with PyYAML (or `uv`), and
the repositories of the products beside this one, for the names and the routes: `charts/tests/products.sh` fetches them. `make data` tests the small data and needs `rqlited`. `make stores`
needs `docker` or `podman` (`ENGINE`). `charts/proof/local.sh` installs one installation on a cluster of its own, with kind.

The check "Tests" compares the charts with the commit of each product in [charts/products.txt](charts/products.txt), so
it answers the same for the same commit here. Move a commit there in the pull request that makes the charts follow that
product, and before a release to the commits of the product's releases. The check "Products" compares with the newest of
each product, on every pull request and once a day. Both are required: when a product moves away from the charts, nothing
merges until the charts follow it.

## Licence

Apache License 2.0. See [LICENSE](LICENSE).
