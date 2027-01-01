# Known limits of the charts

The charts run seven installations on one cluster with one machine: Argo CD, an ingress with a certificate, the profile `small`,
rqlite on a volume, and an object store of a provider. What follows was not shown there, or is missing.

## Not shown on a real cluster

| What | What was shown instead |
|---|---|
| The way back from a release | On a local cluster of [kind](https://kind.sigs.k8s.io): `charts/proof/local.sh` |
| Several machines, and the loss of one | Nothing |
| Heavy load, and the sizes of the profile `small` under it | Nothing |
| That the cluster enforces the network policies | That they are rendered |
| Plain Helm instead of Argo CD | On the same local cluster |
| A daily copy loaded after the volume is lost | On a local cluster of kind: `charts/proof/local.sh` with `DISK=yes` |
| The guest Pi Roam (`guests.piRoam`) | On a local cluster of kind, with a scripted model: `charts/proof/local.sh` with `GUEST` |

## Missing

- **No TLS inside the cluster.** The nodes of rqlite, the stores and the services speak without it. Use a network that encrypts if others
  share your cluster.
- **The token of a service has no audience of its own.** The key service accepts any valid token of the right service account.
- **No quota unless you ask for one, and none for the stores.** `quota` of `charts/odin` bounds the namespace of an installation.
  Set a ResourceQuota on the namespace of the stores yourself. The numbers for the profile `small` are counted, not tried.
- **ClickHouse has no copy.** When its volume is lost, the traces and the record of events are lost.
- **One node of ClickHouse and one of OpenBao.** When one stops, it is away until Kubernetes has started it again.
