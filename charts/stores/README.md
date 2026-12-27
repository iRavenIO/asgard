# charts/stores

The stores that several installations of Odin share: Valkey (cache), NATS (queue), ClickHouse (trace store), RustFS (object store)
and OpenBao (key service). Licence: Apache-2.0.

Each installation in `installations` gets its own user, prefix, databases, account, bucket and keys. A job makes them after every
`helm install` and `helm upgrade`. It is safe to run again.

## Before the installation

Make these Secrets in the namespace of the release. The chart never makes, prints or changes one. Use letters, digits, `-` and `_`
in passwords.

**`stores-admin`** (`adminSecretName`): the administrators of the stores.

| Key | What it is | Needed for |
|---|---|---|
| `cache-password` | the administrator of Valkey | Valkey |
| `trace-store-password` | the administrator of ClickHouse | ClickHouse |
| `object-store-access-key`, `object-store-secret-key` | the administrator of RustFS; for a store of your own a key that may write into the bucket `keyService.backup.bucket` | RustFS, the copy of the key service |
| `queue-route-password` | between the nodes of NATS | NATS |
| `key-service-unseal-key` | exactly 32 random bytes | OpenBao |
| `key-service-token` | an administrator's token | a key service outside, with `keyService.outside.prepare` |

Keep `key-service-unseal-key` in a second place. Without it nothing that was sealed opens again.

**One Secret for each installation** (`installations[].secretName`), with the keys `cache-password`, `queue-password`,
`trace-store-password` and `object-store-secret-key`. The same values go into the namespace of the installation, for `charts/odin`.

## Install

    helm install stores charts/stores -n stores -f my-values.yaml

`helm install` prints the addresses for the values of `charts/odin`.

## Change

- **Add an installation:** make its Secret, add it to `installations`, run `helm upgrade`.
- **Take one away:** take it off the list and run `helm upgrade`. It loses its access; its data stays until a person removes it.
- **Use a store of your own:** set `<store>.enabled` to false and give `outside`. With `outside.prepare` the job makes the parts
  there too. For a NATS of your own a person makes the account, and in the object store of a provider the buckets and keys.
- **The logs of ClickHouse about itself** stay for `clickhouse.logDays` days (7). ClickHouse removes old rows when it merges, so some stay
  a few hours longer. After a change it keeps the old table beside the new one, as `query_log_0`: `DROP TABLE` it by hand.
- **Little disk:** `nats.roomOfEach: small` reserves 1.6 GiB for each installation instead of 6.4. Give `charts/odin` the same word as
  `stores.queue.size`; `charts/hlidskjalf` does it for you.

## Know before use

- `objectStore.ingress` gives the object store an address outside the cluster. Browsers need it for files and media, because Odin
  hands out signed addresses of the store.
- One node of ClickHouse and one of OpenBao run. When one stops, it is away until Kubernetes has started it again.
- The sizes in `values.yaml` are guesses until they are measured.

A user `<name>_odin_grafana` may sign in from no host unless the installation has `grafana: true` in the list. Set it
together with the setting `saga.grafana.clickhouse_password`.

Remove an installation from the list before you delete its Secret: every NATS pod mounts the Secret of each one.
A cache node that came back with an empty volume needs a `helm upgrade`. Give `helm install` a `--timeout` of 15m.
An outside store: its users `odin-<name>` belong to this chart, which disables those it does not know.
