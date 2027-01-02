{{/* The labels a pod is found by. Needs root, component. */}}
{{- define "odin.labels" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .root.Values.name }}
app.kubernetes.io/part-of: odin
{{- end }}

{{- define "odin.meta" -}}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version }}
{{ include "odin.labels" . }}
{{- end }}

{{/* The products that are on, in the order in which their migrations run. */}}
{{- define "odin.products" -}}
{{- $on := list "odin" "heimdall" -}}
{{- range $p := list "huginn" "saga" "muninn" "yggdrasil" "draupnir" -}}
{{- if (index $.Values.products $p).enabled }}{{ $on = append $on $p }}{{ end -}}
{{- end -}}
{{- join "," $on -}}
{{- end }}

{{- define "odin.bucket" -}}{{ .Values.stores.objectStore.bucket | default (printf "odin-%s" .Values.name) }}{{- end }}
{{- define "odin.accessKey" -}}{{ .Values.stores.objectStore.accessKey | default (printf "odin-%s" .Values.name) }}{{- end }}

{{- define "odin.image" -}}
{{- if and (eq .product "draupnir") .root.Values.images.draupnir -}}{{ .root.Values.images.draupnir }}
{{- else -}}
{{- /* The console is the part of Yggdrasil. */ -}}
{{- $part := ternary "console" .product (eq .product "yggdrasil") -}}
{{- $digest := get .root.Values.images.digests .product -}}
{{ trimSuffix "/" .root.Values.images.registry }}/odin-{{ $part }}:{{ .root.Values.release }}{{ with $digest }}@{{ . }}{{ end }}
{{- end -}}
{{- end }}

{{/* What every pod has. Needs root, user. */}}
{{- define "odin.pod" -}}
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .user }}
  runAsGroup: {{ .user }}
  fsGroup: {{ .user }}
  seccompProfile: {type: RuntimeDefault}
{{- with .root.Values.images.pullSecretName }}
imagePullSecrets: [{name: {{ . }}}]
{{- end }}
{{- with .root.Values.scheduling.nodeSelector }}
nodeSelector: {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .root.Values.scheduling.tolerations }}
tolerations: {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{- define "odin.container" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: {drop: [ALL]}
{{- end }}

{{/* One variable from a key of the Secret of the installation. */}}
{{- define "odin.secret" -}}
- name: {{ .name }}
  valueFrom: {secretKeyRef: {name: {{ .root.Values.secretName }}, key: {{ .key }}}}
{{- end }}

{{/* What a program needs in order to start. Needs root, product. The passwords come first: Kubernetes puts them into the addresses. */}}
{{- define "odin.env" -}}
{{- $v := .root.Values -}}
{{ include "odin.secret" (dict "root" .root "name" "RQLITE_PASSWORD" "key" "rqlite-password") }}
{{ include "odin.secret" (dict "root" .root "name" "CACHE_PASSWORD" "key" "cache-password") }}
{{ include "odin.secret" (dict "root" .root "name" "QUEUE_PASSWORD" "key" "queue-password") }}
- {name: ODIN_NAME, value: {{ $v.name | quote }}}
- {name: ODIN_BASE_URL, value: {{ trimSuffix "/" $v.baseURL | quote }}}
- {name: ODIN_TENANT_ID, value: {{ $v.tenantID | quote }}}
- {name: ODIN_{{ upper .product }}_DB_URL, value: {{ printf "http://odin:$(RQLITE_PASSWORD)@%s-rqlite:4001" $v.name | quote }}}
- {name: ODIN_CACHE_URL, value: {{ printf "%s://%s:$(CACHE_PASSWORD)@%s" (ternary "rediss" "redis" $v.stores.cache.tls) $v.name $v.stores.cache.address | quote }}}
{{- $queue := splitn "://" 2 $v.stores.queue.address }}
- {name: ODIN_QUEUE_URL, value: {{ printf "%s://%s:$(QUEUE_PASSWORD)@%s" $queue._0 $v.name $queue._1 | quote }}}
- {name: ODIN_QUEUE_SIZE, value: {{ $v.stores.queue.size | quote }}}
- {name: ODIN_KEYSERVICE_URL, value: {{ $v.stores.keyService.address | quote }}}
- {name: ODIN_KEYSERVICE_ROLE, value: {{ .product }}}
- {name: ODIN_LOG_LEVEL, value: {{ $v.logLevel }}}
{{- if $v.caConfigMapName }}
# The authority of your own certificate is trusted beside the usual ones.
- {name: SSL_CERT_DIR, value: "/etc/odin-ca:/etc/ssl/certs"}
{{- end }}
{{- if eq .product "odin" }}
- {name: ODIN_PRODUCTS, value: {{ include "odin.products" .root | quote }}}
{{- end }}
{{- end }}

{{/* The object store, for the scripts. */}}
{{- define "odin.s3env" -}}
{{ include "odin.secret" (dict "root" . "name" "S3_SECRET_KEY" "key" "object-store-secret-key") }}
- {name: S3_ACCESS_KEY, value: {{ include "odin.accessKey" . | quote }}}
- {name: S3_ENDPOINT, value: {{ trimSuffix "/" .Values.stores.objectStore.endpoint | quote }}}
- {name: S3_REGION, value: {{ .Values.stores.objectStore.region | quote }}}
- {name: S3_BUCKET, value: {{ include "odin.bucket" . | quote }}}
# A folder of this installation alone: not that of another with the same bucket, nor of an earlier one with the same name.
- {name: PREFIX, value: rqlite/{{ .Values.tenantID }}}
{{- end }}

{{/* A job of an earlier release stays when it has ended. With this Argo CD does not count it as a difference. The jobs of the
current release still count: one that is missing or fails is seen. */}}
{{- define "odin.past" -}}
argocd.argoproj.io/compare-options: IgnoreExtraneous
{{- end }}

{{/* The order of things: a wave of Argo CD, and on an upgrade with Helm a hook that runs before anything changes. */}}
{{- define "odin.before" -}}
argocd.argoproj.io/sync-wave: {{ .wave | quote }}
{{ include "odin.past" . }}
{{- if .root.Release.IsUpgrade }}
helm.sh/hook: pre-upgrade
helm.sh/hook-weight: {{ .weight | quote }}
helm.sh/hook-delete-policy: before-hook-creation
{{- end }}
{{- end }}

{{- define "odin.check" -}}
{{- $v := .Values -}}
{{- /* A packaged chart has the digests of its release, and a digest wins over a tag. */ -}}
{{- if and .Chart.AppVersion (ne .Chart.AppVersion $v.release) }}{{ fail (printf "this is the chart of release %s: for release %s take the chart with that version" .Chart.AppVersion $v.release) }}{{ end -}}
{{- if and $v.rqlite.backupAt (ne (include "odin.seconds" $v.rqlite.backupEvery) "86400") }}{{ fail "rqlite.backupAt is the hour of a daily copy, so rqlite.backupEvery: 24h is needed" }}{{ end -}}
{{- if and (eq (int $v.rqlite.nodes) 1) (not $v.rqlite.storage.size) }}{{ fail "rqlite.nodes is 1, so rqlite.storage.size is needed: one node in memory loses its data with every restart" }}{{ end -}}
{{- if and (gt (include "odin.seconds" $v.rqlite.backupEvery | int) 300) (or (ne (int $v.rqlite.nodes) 1) (not $v.rqlite.storage.size)) }}{{ fail "rqlite.backupEvery is more than 5 minutes, so rqlite.nodes: 1 and rqlite.storage.size are needed" }}{{ end -}}
{{- if and (not $v.products.draupnir.enabled) (not $v.frontEnd.address) }}{{ fail "products.draupnir is off, so frontEnd.address is needed: Heimdall sends people to its pages" }}{{ end -}}
{{- if and $v.products.draupnir.enabled $v.frontEnd.address }}{{ fail "frontEnd.address is for an installation without Draupnir" }}{{ end -}}
{{- if and $v.networkPolicy.enabled $v.entry.behindProxy (not $v.entry.from) }}{{ fail "entry.behindProxy is true: name the ingress in entry.from, or set behindProxy to false where callers reach the entry itself. Else any pod writes a false caller address" }}{{ end -}}
{{- range $key, $_ := merge (deepCopy $v.lockedSettings) $v.setup.settings }}
{{- if regexMatch "(password|secret_key|\\.secret|\\.key|token)$" $key }}{{ fail (printf "%s is a secret: values and ConfigMaps hold none. Give it in the console after the installation" $key) }}{{ end }}
{{- end -}}
{{- if and $v.stores.keyService.outside (not (hasPrefix "https://" $v.stores.keyService.address)) }}{{ fail "stores.keyService.outside sends the tokens of the services out of the cluster: the address must begin with https://" }}{{ end -}}
{{- if and (not $v.products.yggdrasil.enabled) (not $v.setup.enabled) }}{{ if and .Release.IsInstall (not $v.rqlite.expectData) }}{{ fail "products.yggdrasil is off, so there is no installer: setup.enabled is needed" }}{{ end }}{{ end -}}
{{- if and $v.entry.tlsSecretName $v.entry.ingress.enabled }}{{ fail "entry.tlsSecretName is for an entry without an ingress: the ingress has its own certificate in entry.ingress.tlsSecretName" }}{{ end -}}
{{- if and $v.entry.ingress.enabled (not (hasPrefix "https://" $v.baseURL)) }}{{ fail "baseURL must begin with https:// behind an ingress" }}{{ end -}}
{{- if $v.setup.enabled -}}
{{- if not (and $v.setup.owner.email $v.setup.secretName $v.setup.keyServiceWarningRead) }}{{ fail "setup needs owner.email, secretName, and keyServiceWarningRead, the tick of the owner" }}{{ end -}}
{{- if not (or (hasKey $v.setup.settings "odin.brand.name") (hasKey $v.lockedSettings "odin.brand.name")) }}{{ fail "setup.settings needs odin.brand.name" }}{{ end -}}
{{- if and $v.products.saga.enabled (not (or (hasKey $v.setup.settings "saga.capture") (hasKey $v.lockedSettings "saga.capture"))) }}{{ fail "setup.settings needs saga.capture: facts or content" }}{{ end -}}
{{- if not $v.stores.traceStore.endpoint }}{{ fail "setup needs stores.traceStore.endpoint" }}{{ end -}}
{{- end -}}
{{- if $v.guests.piRoam.enabled -}}
{{- $g := $v.guests.piRoam -}}
{{- if not $g.host }}{{ fail "guests.piRoam.host is needed: the address people open Pi Roam at" }}{{ end -}}
{{- if eq $g.host (trimPrefix "https://" (trimSuffix "/" $v.baseURL) | splitList ":" | first) }}{{ fail "guests.piRoam.host is the installation's own host: the entry keeps / there, so Pi Roam needs a host of its own" }}{{ end -}}
{{- if not $g.image }}{{ fail "guests.piRoam.image is needed: pin it as name:tag@sha256:..." }}{{ end -}}
{{- if not $g.plugin }}{{ fail "guests.piRoam.plugin is needed: the plugin source written into the guest's pi.json" }}{{ end -}}
{{- if not $g.keySecretName }}{{ fail "guests.piRoam.keySecretName is needed: the Secret with the Heimdall key in the key `key`" }}{{ end -}}
{{- if not (regexMatch "^cli_[a-z0-9_]{1,40}$" $g.clientId) }}{{ fail "guests.piRoam.clientId must be cli_ and 1 to 40 lower-case letters, digits or _" }}{{ end -}}
{{- if not (has $g.ownerBinding (list "heimdall-owner" "none")) }}{{ fail "guests.piRoam.ownerBinding is heimdall-owner or none" }}{{ end -}}
{{- if not (has $g.deviceAccess (list "owner" "members")) }}{{ fail "guests.piRoam.deviceAccess is owner or members" }}{{ end -}}
{{- if or (lt (int $g.refreshMinutes) 1) (gt (int $g.refreshMinutes) 60) }}{{ fail "guests.piRoam.refreshMinutes is 1 to 60" }}{{ end -}}
{{- if not $g.models }}{{ fail "guests.piRoam.models is needed: a compatible endpoint has no catalogue of its own, so name the models Huginn offers (GET /huginn/v1/models)" }}{{ end -}}
{{- end -}}
{{- end }}

{{/* The paths of each service (openapi.yaml of each product; tests/routes.py compares). The first that fits is taken. */}}
{{- define "odin.routes" -}}
- {product: heimdall, service: auth, path: '^/\.well-known/apple-app-site-association$'}
- {product: heimdall, service: auth, path: '^/heimdall/(\.well-known|authorize|token|userinfo|revoke|logout)(/|$)'}
- {product: heimdall, service: auth, path: '^/heimdall/v1/(signin|register|password|me|install|run-credentials)(/|$)'}
- {product: heimdall, service: members, path: '^/heimdall/v1/(users|user-attributes|groups|members|invites|providers|clients)(/|$)'}
- {product: heimdall, service: keys, path: '^/heimdall/v1/(keys|key-clients|key-scopes|signing-keys|signing-uses)(/|$)'}
- {product: odin, service: config, path: '^/odin/v1/(settings|resources|documents|install|brand|portal|products)(/|$)'}
- {product: odin, service: events, path: '^/odin/v1/(events|webhooks|alerts)(/|$)'}
- {product: huginn, service: gateway, path: '^/huginn/(v1/(chat|responses|messages|embeddings|models)|p)(/|$)'}
- {product: huginn, service: catalog, path: '^/huginn/v1/admin(/|$)'}
- {product: huginn, service: meter, path: '^/huginn/v1/(usage|ceilings|limits)(/|$)'}
- {product: huginn, service: jobs, path: '^/huginn/v1/(jobs|files)(/|$)'}
- {product: saga, service: ingest, path: '^/saga/v1/(spans|otlp|scores)(/|$)'}
- {product: saga, service: ingest, path: '^/saga/v1/media$'}
- {product: saga, service: evals, path: '^/saga/v1/(score-configs|review-queues|datasets|experiments|judges|admin/prompts)(/|$)'}
- {product: saga, service: query, path: '^/saga/(v1|shared)(/|$)'}
- {product: muninn, service: data, path: '^/muninn/v1/spaces/[^/]+/(sql|collections|search|memory)(/|$)'}
- {product: muninn, service: store, path: '^/muninn/v1/(spaces|views|admin)(/|$)'}
- {product: yggdrasil, service: web, path: '^/console(/|$)'}
{{- end }}

{{/* 90s or 5m as seconds. */}}
{{- define "odin.seconds" -}}
{{- if hasSuffix "h" . }}{{ mul (trimSuffix "h" . | atoi) 3600 }}{{ else if hasSuffix "m" . }}{{ mul (trimSuffix "m" . | atoi) 60 }}{{ else }}{{ trimSuffix "s" . }}{{ end -}}
{{- end }}

{{/* The end of the name of a Job: a Job cannot change, so its name follows everything that its pod is made of. */}}
{{- define "odin.run" -}}
{{- $v := .Values -}}
{{- list .Chart.Version $v.release $v.images $v.stores $v.baseURL $v.tenantID (include "odin.products" .) $v.lockedSettings $v.upgrade $v.logLevel $v.scheduling $v.caConfigMapName $v.secretName | toJson | sha256sum | trunc 8 -}}
{{- end }}

{{/* Whether the steps of `odin upgrade` are part of this release. Helm says that it is an upgrade; Argo CD never does. */}}
{{- define "odin.upgrading" -}}
{{- if or (eq .Values.upgrade.hooks "always") (and (eq .Values.upgrade.hooks "auto") .Release.IsUpgrade) }}yes{{ end -}}
{{- end }}
