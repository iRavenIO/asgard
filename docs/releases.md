# Releases

What a person who runs Odin has to know. The newest release is first.

## 0.8.0

**New**

- **A run has a credential of its own.** A service that runs agents or programs asks Heimdall for a token for one run: for one user, with a few
  scopes, at most 60 minutes, and ended with the run. Huginn takes calls and Saga takes spans with it. A run and the runs that it started share one
  ceiling of cost. The ceiling survives a loss of the cache, and every answer says what is left of it.
- **Every refusal of Huginn says whether to send the call again**, and how often it was tried already.
- **Groups from the directory of an organisation.** A provider of the kind `oidc` can name the claim that carries them, and which outside group is
  which group of Heimdall. They are set anew at each sign-in. A membership given by hand stays.
- **An auditor**: a role that reads for a time and ends by itself.
- **Signing keys**: a secret that its owner signs with, sealed for one service.
- A lost time-based code can be taken off an account.
- The Pi Roam guest in the chart: its keys in a sidecar, its traces in Saga, more plugins by a value, and who may use its machine.
- Muninn has an S3 door for tools that speak nothing else. **The chart does not run it yet** ([issue 42](https://github.com/iRavenIO/asgard/issues/42)).

**Know before the upgrade**

- There are new migrations: five in Heimdall, three in Huginn. The upgrade makes a copy of the database first, and after the step `finish` only
  that copy leads back to 0.7.
- The upgrade goes from 0.7. An older installation goes to 0.7.0 first.
- An installation cannot have the name of a product. `sleipnir`, `dagr`, `bifrost`, `gleipnir` and `mimir` are such names now.
- The file of the deployment can no longer declare a scope of `dagr`, `sleipnir` or `bifrost`: these scopes are in the program now. Take them out of the file.
- **Upgrade the stores before the installations.** Each installation has more room in the queue now: 64 MiB more, or 16 MiB with `roomOfEach: small`.
  With the old limit its upgrade stops when it makes the streams. The upgrade of the stores restarts the queue. With one node the queue is away
  for a moment; what is written meanwhile is sent afterwards.

## 0.7.0

**Update soon.** This release closes three faults in security. All releases before it have them.

- An act that asks for a new sign-in (a passkey, a new address, an own key, a right given to somebody) now wants a real proof
  of the person: the password, a code, a passkey or a mailed code. A sign-in through an outside provider that did not ask again is no
  proof. The console asks in a small window, without a new sign-in.
- A rule on an attribute of a user also holds when the token was too long to carry the attributes: Huginn then reads them from
  Heimdall's record. Before, such a rule was passed over.
- Text that Saga's judge has to judge cannot speak to the judge any more.

**New**

- A password that somebody else set is good only for choosing an own one, at the first sign-in.
- A key belongs to a client that outlives it. A caller can bound what one run of an agent may cost.
- Saga cuts a dataset into parts and keeps one aside, tries a system text, and says of a comparison: better, worse, not shown, or too few.
- A repeated create or change makes nothing twice, also after a loss of the cache.
- `quota` in the chart sets limits for the namespace of an installation. The chart warns when network policies are off.
- Muninn takes no more memory than its container has, and says beforehand what a small container means for templates.

**Know before the upgrade**

- There are new migrations. The upgrade makes a copy of the database first, and after the step `finish` only that copy leads back to 0.6.
- Own sign-in pages must know the state `new_password` before the upgrade. Without it a person with a given password cannot finish a sign-in there.
- An account that has only an outside provider, in an installation with mail, proves itself by a mailed link. Without mail, whoever runs the
  installation makes a link for a password: `heimdall password-link <address>`.
- The answer of a judge must be one JSON object with a value, alone or in one code fence. An instruction that asks for an introduction must
  be changed. A judge shows `problem` for a day when an answer gave no score for this reason.
- The name of a shared space that is still being made answers 503 `busy`, no longer 409.
- While the upgrade runs, a copy of 0.6 can end an experiment with a system text or parts as `failed`, reason `part_missing`, without a call. "Continue"
  lets it run.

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
