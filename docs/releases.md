# Releases

What a person who runs Odin has to know. The newest release is first.

## 0.6.2

**New**

- `appClients` in the chart gives an app its client from the settings of the installation, so that nobody signs in to register it.
- GitHub builds and signs the release. The images are `ghcr.io/iravenio/odin-<part>`, the charts
  `oci://ghcr.io/iravenio/charts`. Each image is also a file on the release of its own repository, for an installation that
  cannot reach that registry.

**Repaired**

- The pages of documents and the attributes of a user answered "not found" at the address of an installation. The entry did not
  lead `/odin/v1/documents` and `/heimdall/v1/user-attributes` to their services.

## 0.6.1

The release 0.6.0 was not published: its upgrade refused to begin from 0.5. Go from 0.5 to 0.6.1 directly.

**New**

- Documents of the installation, such as the rules a company sets for an app: `documents` in the chart, a page in the console, `document(_:since:)` in the Swift library.
- The role `manager`, which holds only the rights that the owner chose, some of them for one setting, one document or one attribute (`heimdall.manager.rights`). `heimdall.members.roles` says which roles may be given.
- `userAttributes` in the chart gives an attribute of a user a label and a type.
- The console speaks English, Dutch, German and French. Each person chooses the language in their own browser; dates and numbers follow it.
- The sign-in page calls the console "the console of <name of the installation>", not Yggdrasil.

**Know before the upgrade**

- The table of the members is made anew. The release before gives the role `manager` no permission, so a step back is safe for it.
- The upgrade makes a copy of the database first. After its last step, `finish`, only that copy leads back to 0.5: the [README of charts/odin](../charts/odin/README.md), "Upgrade".

## 0.5.3

**New**

- A person who is signed in can link an outside provider, Apple for example, on the account page. The owner can too. The sign-in must be less than ten minutes old.
- An application can name the provider in its sign-in request (`provider=`). The browser then goes to it at once.
- A new installation can have its providers from the start (`signInProvidersSecretName`).
- Argo CD no longer counts the finished jobs of earlier releases as a difference.
- A copy that an upgrade made is deleted after 90 days, also when no later upgrade comes.

**Corrected**

- A new pod waits up to 20 seconds for the cache and does not restart.
- A locked setting that changes with an upgrade shows at once.

**Do before the upgrade**

- An installation with an account page of its own, in place of Draupnir, needs the address `/account/security`. Heimdall sends the browser there after a provider was to be linked. See `docs/own-front-end.md` of Draupnir. Without this page the person sees "not found" after the link was made; the link itself holds.

**Do once after the upgrade, with Argo CD**

- Mark the jobs of older releases, so that they no longer count:
  `kubectl -n <namespace> annotate job --all argocd.argoproj.io/compare-options=IgnoreExtraneous --overwrite`
- Mark the ConfigMap of the first installation too, if there is one:
  `kubectl -n <namespace> annotate configmap <name>-setup argocd.argoproj.io/compare-options=IgnoreExtraneous --overwrite`

**Not changed:** no table is new, so going back to 0.5.2 needs no backup before `finish`.
