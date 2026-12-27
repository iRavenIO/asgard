# charts/hlidskjalf

The whole of Odin on one cluster, from one list. Licence: Apache-2.0.

You write each installation once: its name, its host and its tenant. The chart makes one Application of
[Argo CD](https://argo-cd.readthedocs.io) for the stores that all installations share ([charts/stores](../stores/README.md)) and
one for each installation ([charts/odin](../odin/README.md)). They are separate Applications, so an upgrade of one installation
never touches another.

**State:** seven installations run with this chart, with Argo CD, the profile `small` and the object store of a provider, each on
one machine. Five of them were upgraded from `0.5.1` to `0.5.2` by Argo CD. Not shown yet: several machines, plain Helm on a
real cluster, and `finish: false`. See [KNOWN-LIMITS.md](../KNOWN-LIMITS.md).

## Before you begin

1. Argo CD 2.8 or later runs in the cluster. For charts from a registry, add it to Argo CD as a Helm repository with OCI on.
2. Tell Argo CD to wait for the stores before it begins with the installations. It judges the health of an Application only if
   you add this to its ConfigMap `argocd-cm`:

   ```yaml
   resource.customizations.health.argoproj.io_Application: |
     hs = {status = "Progressing", message = ""}
     if obj.status ~= nil and obj.status.health ~= nil then
       hs.status = obj.status.health.status
       hs.message = obj.status.health.message or ""
     end
     return hs
   ```

   Without it everything begins at once. Even with it an installation can begin before the job of the stores has made its users
   and its bucket, above all one that you add later. Its first tries then fail, and Argo CD tries again up to five times.
3. Make the namespaces and the Secrets. No chart makes, prints or changes a Secret. For an installation called `north`:

   | Secret | Namespace | What it holds |
   |---|---|---|
   | `stores-admin` | `stores` | the administrators of the stores ([list](../stores/README.md)) |
   | `north-odin` | `stores` **and** `north`, with the same passwords | `cache-password`, `queue-password`, `trace-store-password`, `object-store-secret-key`; in `north` also `rqlite-password` |
   | `north-setup` | `north` | the owner's password in `password`, and `mail-password` if the mail server needs one. Only for the first installation |
   | `north-tls` | `north` | the certificate of the ingress |
   | the name in `images.pullSecretName` | `north` | the sign-in to the registry of the images, if it needs one |
   | the names in `stores.objectStore.ingress.tlsSecretName` and `stores.pullSecretName` | `stores` | only if you use them |

   Make `north-odin` in `stores` before `north` goes on the list: without it the queue of everybody does not start again.

## Install

**Use the released chart (`hlidskjalf-<release>.tgz` from your registry), not a checkout of this repository.** The released chart names
every image by its digest. The files here, also those of a tag, name none, so an Application made from them loses the fixed images.

Write a file like [examples/three.yaml](examples/three.yaml) and give this chart to Argo CD as an Application of its own, in the
namespace of Argo CD:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: hlidskjalf, namespace: argocd}
spec:
  project: default
  source:
    repoURL: registry.example.org/charts
    chart: hlidskjalf
    targetRevision: 0.5.2
    helm:
      values: |
        # your file
  destination: {server: https://kubernetes.default.svc, namespace: argocd}
  syncPolicy: {automated: {prune: true}}
```

`helm install hlidskjalf charts/hlidskjalf -n argocd -f my-values.yaml` makes the same Applications.

## What follows from the name

| For the name `north` | It is |
|---|---|
| Application | `odin-north` |
| namespace | `north`, unless you give `namespace` |
| Secrets | `north-odin`, `north-setup`, `north-tls` |
| bucket and its user | `odin-north` |
| user in the cache, the queue and the trace store | `north` |
| entry in the list of `charts/stores` | written for you |
| addresses of the stores | written for you; for a trace store of your own give `common.stores.traceStore.endpoint` |

`name`, `tenantID` and `namespace` never change after the installation.

Every other value of `charts/odin` goes into `common`, for all installations, or into `values` of one. The values of one win. The
name of the brand is the name of the installation, and Saga records facts without content, until you set `odin.brand.name` and
`saga.capture` in `setup.settings`.

## From the first installation to installed

Each installation has one switch, `installed`. Argo CD always renders a chart as if it were new, so the chart cannot see it.

| | `installed: false` | `installed: true` |
|---|---|---|
| When | until the first installation has ended | after it |
| `odin setup` | runs, if you gave an `owner` | does not run; you may delete the Secret `north-setup` |
| An empty database | is a new installation | is refused: the data is loaded from the newest copy (`rqlite.expectData`) |
| `odin upgrade` before and after a new release | does not run | runs (`upgrade.hooks: always`) |

1. Install with `installed: false`.
2. Wait until the Application `odin-north` is healthy and synced, and sign in once as the owner.
3. Set `installed: true`. The steps of `odin upgrade` run once and say "nothing to do".

**Never change the release of an installation that still says `installed: false`.** The steps of `odin upgrade` do not run then:
no copy of the database is made before the change.

### Build an installation again from its copies

After its pods are gone, or on a new cluster with the old bucket and the old keys, the database must come before the steps of
`odin upgrade`. Use the release that ran last, and these values until the installation is healthy:

```yaml
installed: false
values: {rqlite: {expectData: true}}   # an empty database is refused
```

Leave `owner` out: the owner is in the data. Then set `installed: true`.

## Upgrade one installation after the other

`release` at the top is for every installation that names none of its own. To go from 0.5.0 to 0.6.0:

1. Give every installation `release: 0.5.0`.
2. Set the common `release: 0.6.0`, and `targetRevision` of the Application `hlidskjalf` to the same. This takes the stores of
   0.6.0; no installation changes.
3. Set `release: 0.6.0` on one installation. Wait until it is healthy. Go on with the next.
4. When all are done, remove the releases of the installations.

With charts from git an installation with a release of its own also needs `revision`, the tag or commit where its `charts/odin` is.

An installation may be at most one minor release away from the common release. The chart refuses more. If a step before the
change fails, the old release keeps running: see "Upgrade" in [charts/odin](../odin/README.md). A failed job stays. Correct the
cause, delete the job and press "Sync".

## Take an installation off the list

Its data is not deleted. This happens:

| What | After you take `north` off the list |
|---|---|
| The Application `odin-north` | Argo CD deletes it, if the Application `hlidskjalf` prunes. Without pruning it stays and is shown as "requires pruning" |
| Its pods, volumes, Secrets and namespace | stay. The Application has no finalizer, so Argo CD deletes nothing that it installed |
| Its access to the stores | is closed at the next sync of the stores. The pods still run and can no longer work |
| Its data in the stores: bucket, databases, streams, keys | stays |

Put the entry back to undo it: Argo CD takes the same objects over again, and the access returns.

The database of an installation (rqlite) lives in the memory of its pods, with a copy in the bucket about every minute. So take
one away in this order:

1. Stop everything that writes: `kubectl -n north scale deployment --all --replicas=0`. rqlite goes on. Argo CD does not start
   the rest again until the next change of this installation.
2. Ask for a copy: `kubectl -n north exec north-rqlite-0 -c keeper -- touch /tmp/keeper/wake`, and where rqlite has three nodes
   also with `-1` and `-2`. The one that leads says in its log that it kept a copy, or that all data is in one:
   `kubectl -n north logs north-rqlite-0 -c keeper`. After step 3 no copy can be made.
3. Take the entry off the list.
4. Only if you want the pods gone: delete the namespace. **Never delete the bucket or the keys of the key service if you may need
   the data again.**

Adding or removing an installation restarts the nodes of the shared queue, one after the other. With one node the queue is away for
some seconds, for everybody.

Do not press "Delete" on `odin-north` in Argo CD with "Foreground" or "Background": that deletes its pods. "Non-cascading" does not.

## The small profile

[profiles/small.yaml](profiles/small.yaml) is for one node, arm64 or amd64, with about 45 GiB of free disk and up to three
installations with every product. Give it before your own file: `-f profiles/small.yaml -f my-values.yaml`. In an Application write
`valueFiles: [profiles/small.yaml]` beside `values`. Its sizes are not measured under load.

| | Disk | Memory asked | Memory at most |
|---|---|---|---|
| The stores | 32 GiB: queue 6, files 12, traces 10, cache 3, keys 1 | 2.1 GiB | 5.5 GiB |
| Each installation | 1 GiB for its databases | 1.4 GiB | 7.5 GiB |
| Three installations and the stores | 35 GiB | 6.3 GiB | 28.0 GiB |

Jobs, images and the system come on top. The images of the stores and tools are about 0.6 GiB packed, and more unpacked.

It needs Odin 0.5.1 or later: the programs before it do not know the small size of the queue.

What it does not survive, compared with the full profile:

| What fails | Full profile, on several machines | Small profile |
|---|---|---|
| The machine stops for a while | Odin goes on, but for traces and the key service while they start elsewhere | everything is away until it is back. Nothing is lost: rqlite has its data on a volume |
| The machine or its disk is lost | files, queue and cache have copies; traces and keys depend on their volume | **everything is lost: files, traces, keys, and the copies of the databases, which are in the same object store.** With a store of your own elsewhere the files and the copies stay, and up to a day of the databases is lost |
| One pod of the queue, the object store or the cache stops | the others take over | that store is away until the pod is back; a third of the cache for one node of it |
| One pod of a service stops | the second copy answers | that part is away until the pod is back |
| The volume of files or traces fills | later | sooner: 12 and 10 GiB. Watch them |

So copy the bucket of every installation, the bucket `odin-key-service` and the unseal key to another machine.

## How long things stay

`keep` holds the days of everything that grows, in one place; an entry may have a `keep` of its own. For one day of traces and logs:

```yaml
keep: {traceDays: 1, traceFactsDays: 1, logDays: 1}
```

A change reaches the installation at the next sync. What is given here cannot be changed in the console. Traces go within some
hours after their time, when ClickHouse merges. Events stay 30 days at least, and the records of usage have no number here.

## An object store of your own

RustFS in the cluster is what you get by itself. To use the S3 of a provider instead, switch it off and give your own:

```yaml
stores:
  objectStore:
    enabled: false
    region: eu-1
    outside: {address: https://s3.example.org}
  keyService:
    backup: {bucket: north-keys}          # the daily copy of the key service
installations:
  - name: north
    objectStore: {bucket: north-files, accessKey: "the id of the key"}
```

1. Make a bucket and a key for every installation, and a bucket for the key service. Nothing is made there for you.
2. Put the secret half of the key of an installation into its Secret as `object-store-secret-key`, in both namespaces.
3. Put the key for the bucket of the key service into `stores-admin` as `object-store-access-key` and `object-store-secret-key`.
4. Allow the address of the installation in the bucket's CORS rules, if the provider asks for that: browsers send files there.

The store must speak S3 with addresses of the form `https://host/bucket/key`. Files, media and the copies of the databases go there.
Traces, the queue and the cache stay on the volumes of the cluster. An installation without a key of its own is refused.

## Without Argo CD

Both charts work with plain Helm. This chart still writes their values for you:

```sh
helm template hlidskjalf charts/hlidskjalf -n argocd -f my-values.yaml > applications.yaml
yq 'select(.metadata.name == "hlidskjalf-stores") | .spec.source.helm.values' applications.yaml > stores.yaml
yq 'select(.metadata.name == "odin-north") | .spec.source.helm.values' applications.yaml > north.yaml
helm upgrade --install stores charts/stores -n stores -f stores.yaml --timeout 15m
helm upgrade --install north charts/odin -n north -f north.yaml --timeout 40m
```

The names `stores` and `north` of the releases matter: the addresses follow from them. Run it again after each change of your file.
You keep the order: the stores first, then one installation after the other. Set `installed: true` after the first installation
here too.

## What it refuses

- a name, host, tenantID or namespace that is there twice, and the namespace of the stores or of Argo CD
- a name that `charts/odin` does not take
- a release more than one minor release from the common one. A step to the next major, X.0, is let through, and the program checks it
- an installation without Draupnir that names no `frontEnd`, and one without Yggdrasil that names no `owner`
- a store that is off without its address outside, and a queue too small for all installations
- `upgrade.hooks` and `setup.enabled` in your values: they follow from `installed` and `owner`
- a value it does not know

## Test

    tests/render.sh

It needs `helm`, and `python3` with PyYAML or `uv`. It gives every rendered Application to the chart it names, and compares three
installations with the files a person writes by hand (`charts/odin/installations`). `values.schema.json` is made from the schemas of
the two other charts: after a change there run `python3 tests/schema.py write`.
