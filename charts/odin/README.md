# charts/odin

One installation of Odin for one product, with its own rqlite. Several installations share the stores of `charts/stores` and
nothing else. Licence: Apache-2.0.

## Before the installation

1. Install `charts/stores` with this installation in its list: the same `name`, and the namespace of this release.
2. Make the Secret `secretName` in the namespace of this release. The chart never makes, prints or changes one. Use letters,
   digits, `-` and `_` in passwords.

   | Key | What it is |
   |---|---|
   | `rqlite-password` | the user `odin` of this installation's rqlite |
   | `cache-password`, `queue-password`, `object-store-secret-key` | as in the Secret of `charts/stores` |
   | `trace-store-password` | as in the Secret of `charts/stores`; needed with `setup` |

3. Make the other Secrets you use: `images.pullSecretName`; `entry.ingress.tlsSecretName`; `setup.secretName` with `password` and,
   if the mail server needs one, `mail-password`; `toolClientsSecretName` with `tools.json`;
   `signInProvidersSecretName` with `providers.json`.

## Sign-in providers from the start

`providers.json` is a list. Each entry has the fields of a provider in the console, and an `id` that you choose:

```json
[{"id": "idp_apple", "kind": "apple", "name": "Apple", "client_id": "org.example.app",
  "client_secret": "{\"team_id\":\"…\",\"key_id\":\"…\",\"private_key\":\"…\"}"}]
```

- `kind` is `google`, `microsoft`, `apple`, `github` or `oidc`. Only `oidc` needs an `issuer`.
- An application can name the `id` in a sign-in request (`provider=idp_apple`), so choose the same one for every installation.
- Heimdall makes a provider once, when no provider has that id. After that you change it in the console. The file changes nothing of it.
- A provider that you delete in the console comes back while the file names it. Take it out of the Secret first, or switch it off.
- A wrong entry is left out, and the log of `heimdall-members` says so (`provider.not_made`). The other entries are made.

## Documents of the installation

An app can read one document that holds for everybody who is signed in, such as the rules of a company. Name it in
`documents`, at most four:

```yaml
documents: [{name: example.policy, label: "Rules of the app"}]
```

An admin writes its content, up to 256 KiB, with `PUT /odin/v1/documents/example.policy`. Odin keeps the last ten versions and
does not read them. **After a copy of the database was loaded,** write each document once more with `?above=<version>`, the last
version that an app reports: an app may refuse a lower one.

## A person who may do only some things

Give them the role `manager` and lock what a manager may do, or let the owner write it in the console:

```yaml
lockedSettings:
  heimdall.manager.rights: [heimdall.users.read, "heimdall.users.attribute.write:desk", "odin.documents.write:example.policy"]
  heimdall.members.roles: [admin, manager]     # the roles that may be given here
userAttributes: [{name: desk, label: "Example desk", type: boolean}]
```

The rights that can be given are in [roles.go of Heimdall](https://github.com/iRavenIO/heimdall/blob/main/internal/domain/roles.go).
Everything else is refused by the server.

## The client of an app

An app that signs people in has a client. Name it here, and Heimdall makes it within minutes after the start. Nobody has to
sign in to the console for it.

```yaml
appClients:
  - id: cli_example_app                          # you choose it: cli_ and small letters, digits or _
    name: Example
    redirect_uris: ["org.example.app:/callback"]
    direct_signin: true                          # the app signs people in with screens of its own
    own_app: true                                # an app of the installation's own: it may also manage the person's account
    scopes: [openid, email, profile, offline_access]
```

- Each is a public client and has no secret. The client of a server has one, so make it in the console.
- `own_app` gives the app more than another app has. In the console only the owner can give it. Whoever writes the values can too.
- A client is made once. After that it is changed in the console, and a change here does nothing. A client that is deleted in
  the console comes back while it is named here.
- `logout_uris` and `allowed_origins` are for an app in a browser.
- The service `heimdall-members` says `client.named` in its log, or `client.not_made` with the id.

## A guest: Pi Roam

`guests.piRoam` installs an unmodified [Pi Roam](https://pi.dev/roam) next to this installation, off by default. People sign in with Heimdall,
its models come from Huginn, and its data lies on a volume of its own. It is a guest: it uses Odin's doors and writes nothing into Odin.

```yaml
guests:
  piRoam:
    enabled: true
    host: roam.example.org
    image: registry.example.org/iraven/pi-roam:1.12.0@sha256:...
    keySecretName: roam-key
    models: [{id: claude-sonnet-4-6}]
```

Before the installation:

1. Make the Secret `keySecretName` in the namespace of this release, with a Heimdall key in the key `key`. The key needs the scopes
   `huginn.call` (the models) and `heimdall.users.read` (the users and the groups). An owner, an admin or a developer makes such a key in
   the console; the chart never makes one.
2. Let the address `host` lead to this cluster, with its certificate. It must not be the installation's own host: the entry keeps `/` there.
3. Name the models Huginn offers (`GET /huginn/v1/models`) in `models`. A compatible endpoint has no catalogue of its own, and an entry
   without models is refused.

What the chart makes: a volume; one pod, which keeps Pi Roam's data in `/data/pi` and the key of its file vault beside it, with a sidecar
that holds the keys of the installation; a service; an ingress on `host`; a network policy; the three files of `/etc/pi` (Pi Roam's
`pi.json` with the plugin, `models.json` for Huginn, `odin.sign-in.json` for the plugin); and the guest's client in Heimdall
(`cli_pi_roam`, whose redirect address is `https://<host>/_pi-roam/sign-in/odin/callback`).

- **People.** Every `refreshMinutes` the guest reads Heimdall's users and groups. A person is made for every user, renamed with the user,
  and removed when the user is deleted in Heimdall, which ends that person's sign-ins and takes what was theirs with them. A suspended
  user keeps their person and loses every sign-in. Only people of that roster can enter.
- **Groups.** Heimdall's groups are mirrored, and one group per role (`odin-admin`, `odin-owner`, and so on) is kept beside them. A
  group in Pi Roam carries no role: its owner grants a role to a mirrored group once, in Pi Roam, and membership follows Odin from then on.
- **The owner.** With `ownerBinding: heimdall-owner` Heimdall's owner becomes Pi Roam's owner at the first sign-in, and nobody has to
  open an owner link. A transfer of ownership in Heimdall does not move that; an owner link (`pi-roam login --link` in the pod) is needed
  then.
- **The invite page.** Pi Roam's own invite page stays reachable. Closing it is left to the ingress controller.
- **The volume.** Pi Roam refuses to start if other users can write to the parent of its data directory. An init container makes only
  the two folders of the guest on its volume, `pi-roam` and `pi-roam-uploads` (files attached to messages), private to user 1000 before
  Pi Roam starts; it does not change the root of the claim or existing files. **Nothing copies this volume**: the copies of this chart
  hold the small data only. To copy it, scale the guest to 0 first, and take both folders with their owners and modes.
- **The home folder.** The guest's home is an `emptyDir`: what an agent writes there without a folder of its own is lost when the pod goes.
  The data of Pi Roam itself, what its sessions keep in their own stores and the files attached to messages are on the volume.
- **The keys.** What an agent runs on the guest's own machine runs as the guest's user and reads whatever the guest can. So the Secrets
  `keySecretName` and `sagaKeySecretName` are mounted only in the sidecar `key-proxy` (nginx, `images.entry`), which has another user and
  listens on loopback. It adds the key to these requests, replaces any authorization that came with them, and refuses every other:
  `POST /huginn/v1/chat/completions`, `GET /heimdall/v1/users` with `limit` and `cursor`, `GET /heimdall/v1/groups` and, with Saga,
  `POST /saga/v1/spans`. Agents can still send these requests: they can call every model the key may call, read the list of users and
  groups, and write spans. Give the keys no more scopes than named here, and bound the model calls with a ceiling in Huginn. A key
  replaced in its Secret is taken without a restart.
- **The guest's own machine.** `guests.piRoam.deviceAccess` says who may use it: files, attachments, terminals, and the commands of agents.
  With `owner`, the default, only Pi Roam's owner does, and everybody else chats with the models without them. **`members` gives it to
  everyone Pi Roam's roles give it to. Each of them can then read the server's files, its vault key and database among them, and the
  attachments of all other users**, because everything there runs as one user in one file system. Do not set it for people who may not see
  each other's files until Pi Roam keeps each user's storage apart. Only these values change it, no page and no role in Pi Roam.
- **The network.** The guest calls Heimdall, Huginn and Saga through `baseURL`, as any other program does, and reaches no service directly.
  It needs a certificate there from a public authority: `caConfigMapName` is not given to the guest.
- **The three files** are mounted individually as read-only files in `/etc/pi`. Pi Roam checks their ownership and modes, so the chart
  does not expose the symlinks from a ConfigMap directory. Policy changes restart the pod.
- **The image** comes from the repository `odin-pi-roam`: Node 26.15.1, a pinned Pi Roam, and the plugin at `/opt/odin-sign-in`.
  `guests.piRoam.plugin` is the source written into `pi.json`, and `guests.piRoam.plugins` a list of more sources after it, empty at
  first. Every one is trusted server code of the guest, and a person there cannot switch it off. The sign-in plugin must know the settings `serviceURL` and `deviceAccess`: an
  image before `odin-pi-roam` 0.2.0, which wants `keyFile`, does not sign anybody in with this chart, so change the chart and the image
  together.
- **Saga traces.** With Saga enabled, set `guests.piRoam.sagaKeySecretName` to a separate Secret whose `key` holds an installation key
  scoped only to `saga.ingest`. Use a guest image with the Saga exporter. Completed runs report linked turns, model requests and tool
  calls with timing and status only, not conversation or tool contents. The exporter is off if the Secret is not configured.
- **Muninn.** With `guests.piRoam.muninn: true`, off by default, a person can let the agents of a private session of theirs search their own
  Muninn. It needs `products.muninn`, and gives the guest's client the scope `muninn.user`. A client is made once: where the guest is installed
  already, add `muninn.user` to `cli_pi_roam` in the console. People's tokens lie in Pi Roam's vault, whose key is on the guest's volume, and
  the sidecar does not protect them. Leave it off with `deviceAccess: members`.
- **A quota.** The guest counts in `quota`: one pod with the requests and limits of `guests.piRoam.resources`, and 10m CPU, 32Mi and a limit
  of 128Mi for the sidecar. There is no second one during a roll-out.

## What the images must be

| Image | Runs as user | Writes to |
|---|---|---|
| `odin-heimdall`, `odin-odin`, `odin-huginn`, `odin-saga`, `odin-muninn` | 65532 | the folders the chart mounts: `/tmp` of the upgrade jobs, the work folder of Muninn |
| `odin-console`, `odin-draupnir` | 65532 | mounted folders only |
| `images.entry` (nginx, unprivileged; also the sidecar of the guest) | 101 | `/tmp` |
| `images.rqlite`, `images.curl` | 1000 | mounted folders only |

The root of every container is read-only. Each image of a product is Apache-2.0: it carries `/LICENSE` and the label
`org.opencontainers.image.licenses`. Pin an image of another maker as `name:tag@sha256:...`; `crane digest <name:tag>` tells
the digest. The values name tags only, because nothing was looked up in a registry.

## Install

    helm install north charts/odin -n north -f my-values.yaml

These values are needed: `name`, `baseURL`, `tenantID`, `release`, `secretName`, `images.registry` and the addresses in `stores`.
In the list of `charts/stores`, an installation without a namespace is in the namespace called `name`.

`installations/` holds the values of three installations and, for each, the file of `odin setup` that the chart makes of
them. Every address, tenant and owner there is made up.

## Switch a product on or off

Set `products.<product>.enabled` and run `helm upgrade`. Heimdall and Odin are always on. Without Draupnir give
`frontEnd.address`: the entry then sends /signin, /verify, /reset and every other path that no product claims to that front end.
The entry asks for that address while it runs and starts without it. Give it as `service.namespace.svc`, as a service of this
namespace, or as a name the cluster can look up anywhere.

## Upgrade

Change `release` and run `helm upgrade --timeout 40m`, one release at a time. A chart from a registry belongs to one release:
take the chart with the same version. The chart runs `odin upgrade`: `check`, `backup`
and `expand`, then the migrations of each product, all before anything else changes. When one of these fails, the upgrade ends
and the old release keeps running. After the services are replaced it runs `wait` and `finish`. When one of those fails, the
new release runs and the installation still says that an upgrade was begun: correct the cause and run `helm upgrade` again.
With `upgrade.finish: false` the upgrade ends before `finish`; upgrade again with `true` when you are sure.

Read the log of the failed job before you try again. Two values help where it asks: `upgrade.settle` when `check` names
`odin upgrade settle`, and `upgrade.oldCopiesChecked` when a job cannot see the old copies and you have seen that none runs.

`helm rollback` runs no `odin upgrade` step and undoes nothing. Going back to revision 1 also makes the migration jobs of
that release, and its setup job, again: there they are ordinary objects. Before `finish`, the old release runs on the new tables: go back to it
freely. After `finish` the old release refuses to start, and only the backup leads back: scale the services to 0, `restore` the backup
that `odin upgrade backup` named (below), remove the entry `<name>:odin:install` from the cache,
which still names the new release, and install the old release again.

With Argo CD a failed job stays, and each later sync meets it again: delete it (`kubectl delete job <name>`) once you have
corrected the cause.

The finished jobs of earlier releases stay, for their logs. From 0.5.3 Argo CD does not count them as a difference. The jobs made
by an older release still count. Mark them once, after the upgrade to 0.5.3, or delete them:
`kubectl -n <namespace> annotate job --all argocd.argoproj.io/compare-options=IgnoreExtraneous --overwrite`. Do the same for the
ConfigMap `<name>-setup` when setup is off now.

A copy that an upgrade made is deleted 90 days later, except while its upgrade has not ended.

Setup makes the owner through `baseURL`. So the address must lead to this cluster, with its certificate and ingress, before the
installation starts. Setup first asks the address who it is, for up to five minutes, and sends the owner's password only when this
installation answers. After that it fails and says so; nothing was sent, and it can run again.

The setup job fails when it has not ended after `upgrade.deadlineSeconds` and 600 seconds more, 35 minutes as the chart
comes, also when its pod could not be made or started. Kubernetes then removes the pod and its log: `kubectl describe job` and
the events of the namespace say what happened.

Where setup did not end, for example with a wrong mail address, correct the cause, delete the failed job and upgrade with
`setup.again: true`:

    kubectl -n <namespace> delete job -l app.kubernetes.io/instance=<name>,app.kubernetes.io/name=setup

Without the deletion, a job whose values of setup did not change keeps its name and does not run again, for example after you
made a missing Secret or gave the quota more room.

With Argo CD set `upgrade.hooks: always` after the first installation: Argo CD never says that it upgrades.

## The small data

### How large it may be

A copy of the database takes little memory, a load takes much. A database that is too large for the limit is copied but
cannot be loaded, so keep it below this table. The rows for 100 and 300 MB were measured with `rqlited` 10.9.1 on one node
(its process took 690 MiB and 1420 MiB, its folder 200 MB and 600 MB); the other sizes are reckoned from them.

| `rqlite.resources.limits.memory` | largest database | `rqlite.volumeSize`, at least | `rqlite.keeper` memory limit, at least |
|---|---|---|---|
| 768Mi | 60 MB | 256Mi | 128Mi |
| 1Gi | 100 MB | 384Mi | 192Mi |
| 2Gi | 250 MB | 768Mi | 384Mi |
| 4Gi | 600 MB | 2Gi | 768Mi |

### In memory or on a disk

| | `nodes` | `storage.size` | Every node stops | One machine is lost |
|---|---|---|---|---|
| In memory, as it comes | 3 | none | the newest copy is loaded | the other two go on |
| On a disk, three machines | 3 | such as 1Gi | nothing is lost | the other two go on |
| On a disk, one machine | 1 | such as 1Gi | nothing is lost | the newest copy is loaded |

With one node on a disk `rqlite.backupEvery: 24h` is allowed, so that the object store gets one copy a day and not one a minute.
The first copy is made within a minute after the tables of the products are there, and a copy that failed is tried again every
minute. `backupAt: "03:00"` gives the daily copy an hour, in UTC. After a restart
one is made at once too, if the data has changed. `storage` sets the size of the volume and its class. Choose before the first installation: Kubernetes does not let a
StatefulSet change its volumes. To change it later, make a copy, delete the StatefulSet, and upgrade: the copy is loaded.

To have a copy made now, touch a file in every pod of rqlite, and read in the log of the keeper that it kept one:

    kubectl -n <namespace> exec <name>-rqlite-0 -c keeper -- touch /tmp/keeper/wake

### The copies

rqlite keeps its data in memory or on its volume. A program beside each node, the keeper, copies the database to the bucket whenever it changed,
each time under a new key below `rqlite/<tenantID>/auto/`, with a checksum. The key is a number that only grows and that the
database holds too: no clock decides which copy is the newest, and a database that is behind a copy is closed and loads it.
It keeps all copies of the last hour, one an hour for two
days and one a day for `rqlite.keepDays`.

An empty database is not ready until it has been filled with the newest copy that is whole. A half or broken copy is passed
over, and the log of the keeper says which. The database starts empty only where the store answers and holds no sign of
earlier data. Set `rqlite.expectData: true` after the first installation: then it never starts empty.

### What is lost at most

A copy is made every `rqlite.backupEvery` (one minute) when the data changed. The table is for three nodes in memory. With
`rqlite.storage` a stop loses nothing, and a lost volume of a single node loses what was written after the newest copy: with
`24h` up to a day.

| What happens | What is lost |
|---|---|
| One node of rqlite stops or is replaced | Nothing. |
| Two nodes are lost and the third is up to date | Nothing. |
| Two nodes are lost and the third was behind or cut off | What was written after the newest copy, and what was written into the old data until the database closed. |
| All three stop | What was written after the newest copy: about a minute, longer while the object store takes no copy. |
| The newest copy is broken or half, and all three stop | What was written after the newest whole copy. |
| A copy cannot be given or is refused, and you set `rqlite.passOver` | What was written after the older copy that is loaded. |
| You use `restore` | What was written after that backup was made. |

One gap stays. The node that loads asks directly before the load whether it still leads and the gate is as it was. If the lead
moves to another node, that one opens the database, people write, and the lead moves back, all within the upload of one copy,
then those writes are lost. It takes two changes of the lead within a few seconds.

### Loading a backup

One command, in any pod of rqlite. It takes the key of a copy in the bucket (such as the backup of `odin upgrade`,
`<tenantID>/odin/backup/<name>.sqlite`), a file in the pod, or `-` for standard input:

    kubectl -n <namespace> exec <name>-rqlite-0 -c keeper -- sh /scripts/keeper.sh restore <tenantID>/odin/backup/<name>.sqlite
    kubectl -n <namespace> exec -i <name>-rqlite-0 -c keeper -- sh /scripts/keeper.sh restore - < backup.sqlite

It makes the backup the newest copy, the database closes, the backup is loaded, and the command says so. Everything written
since the backup is gone. Stop the services first. Never load anything with `/db/load` yourself: the keeper would load the
newest copy over it.

A lost volume needs no command: an empty database loads the newest whole copy by itself. This was shown on a local cluster
of [kind](https://kind.sigs.k8s.io) with `rqlite.nodes: 1`, a volume, a daily copy and `rqlite.expectData: true`
(`charts/proof/local.sh` with `DISK=yes`). The proof asked for the copy itself and did not wait for the hour of the day:

- After the volume was deleted, the pod was not ready while the object store was away. When the store was back, the copy of
  the day was loaded: what was written before the copy was there, what was written after it was gone.
- With a store that held no copy the pod stayed not ready and said `no whole copy, although one is expected`.

### When the pods of rqlite are not ready

Read `kubectl logs <name>-rqlite-0 -c keeper` (and of 1 and 2); the node that leads says why.

- The store does not answer, or the bucket is missing: correct that. Nothing else is needed.
- No copy is whole, although one is expected: give a good backup to `restore` (see "Loading a backup").
- A copy cannot be given by the store or is refused by rqlite: after three tries the pod says so (`kubectl describe pod`).
  Correct the store, or accept the loss of what was written after the older copy and set `rqlite.passOver` to the number the
  pod names, or use `restore`.
- A copy ahead of the database is broken: the database stays closed. Set `rqlite.passOver` to the number the pod names to keep
  the database's own data, or use `restore`.
- You want an empty database: remove everything below `rqlite/<tenantID>/` in the bucket and set `rqlite.expectData: false`.

## A quota for the namespace

On a shared cluster, `quota` bounds what one installation takes. It is off by default. These numbers fit an installation with every
product and the profile `small` of `charts/hlidskjalf`:

```yaml
quota:
  enabled: true
  hard: {requests.cpu: "1", requests.memory: 4Gi, limits.memory: 20Gi}
  # For pods that are not of this chart: without requests and a memory limit the quota refuses them.
  limitRange:
    limits:
      - {type: Container, defaultRequest: {cpu: 10m, memory: 64Mi}, default: {memory: 256Mi}}
```

**They are counted from the chart, and not tried on a cluster.** The count is one rolling update, where each Deployment has one
pod more, with the migration jobs, setup, the watch of the copies and one step of `odin upgrade` at once (its steps run one after
another), `monitoring` on:

| | Running | One more pod of each Deployment | Jobs | Sum |
|---|---|---|---|---|
| `requests.cpu` | 265m | 205m | 360m | 830m |
| `requests.memory` | 1440Mi | 1120Mi | 544Mi | 3104Mi |
| `limits.memory` | 7680Mi | 6528Mi | 3712Mi | 17920Mi |

- With other sizes, more copies or your own products count again. The profile `small` stands under your values, and the values of
  `charts/odin` without it ask for much more.
- **Do not put `limits.cpu` in `hard`.** No container of the chart has a CPU limit, so every pod would be refused. A default CPU
  limit in `limitRange` would get round that, and slow every program down to it.
- Every container, also those that run first and those of the jobs, has `requests.cpu`, `requests.memory` and `limits.memory`.
  If you give `resources` of your own, give all three: a pod that misses one of those that the quota counts is refused. No pod
  appears, and `kubectl -n <namespace> get events` says which one is missing.
- A quota that is too small refuses the new pods too. The roll-out waits and the old pods go on. The jobs of the migrations,
  of the upgrade and of setup fail at their deadline.
- Under plain Helm the jobs before an upgrade run before a changed `quota` is applied. To raise it for a new release, upgrade once
  with the new quota and the old release first. Argo CD applies the quota first.

## Know before use

- Writes can be lost: see "What is lost at most". Turn `monitoring` on: it warns when the copies are late and when the memory fills.
- The port on which the nodes of rqlite talk has no password and no TLS: only the network policy guards it. Use a network
  that enforces policies. Between a program and a store nothing is encrypted unless you give `https`, `rediss` or `tls`.
- With `rqlite.apart: true` and a machine gone for good, the nodes cannot form a cluster again after a full stop.
- Switching `stores.keyService.outside` on for an installed release takes two upgrades: the migration jobs need the right
  that the first one makes. A key service outside gets each service's own token, and each service may then review tokens.
- Services may call every pod in the cluster: providers and webhooks can be there. A guest from a chart of its own that lets
  people name addresses should reach less: give its pods the label `odin/outward: own` and a network policy for the way out.
- Pods call each other through `baseURL`, so they must be able to reach it.
- Keep `networkPolicy.enabled` true, on a network that enforces policies: without it any pod can reach the services directly and
  write a false caller's address. With `entry.behindProxy` name the ingress in `entry.from` as well: whoever else reaches the entry
  can write a false address.
- The sizes in `values.yaml` are guesses until they are measured.
