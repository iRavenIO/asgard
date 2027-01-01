{{/* Puts `from` over `into`, in place. Unlike mergeOverwrite it also takes false, 0 and "". */}}
{{- define "hlidskjalf.over" -}}
{{- $into := .into -}}
{{- range $k, $v := .from -}}
{{- if and (kindIs "map" $v) (kindIs "map" (get $into $k)) -}}
{{- include "hlidskjalf.over" (dict "into" (get $into $k) "from" $v) -}}
{{- else -}}
{{- $_ := set $into $k $v -}}
{{- end -}}
{{- end -}}
{{- end }}

{{- define "hlidskjalf.release" -}}{{ .one.release | default .root.Values.release }}{{- end }}
{{- define "hlidskjalf.namespace" -}}{{ .one.namespace | default .one.name }}{{- end }}

{{/* The release and the namespace of charts/stores decide the addresses of the stores. */}}
{{- define "hlidskjalf.storesNamespace" -}}{{ .Values.stores.namespace | default "stores" }}{{- end }}

{{/* What the schema cannot judge. */}}
{{- define "hlidskjalf.check" -}}
{{- $common := splitList "." .Values.release -}}
{{- $names := dict -}}{{- $hosts := dict -}}{{- $tenants := dict -}}
{{- $spaces := dict (include "hlidskjalf.storesNamespace" .) "the stores" .Release.Namespace "Argo CD" -}}
{{- range $one := .Values.installations -}}
{{- $n := $one.name -}}
{{- if hasKey $names $n }}{{ fail (printf "installations: the name %s is there twice" $n) }}{{ end -}}
{{- $_ := set $names $n true -}}
{{- /* Without the port: an Ingress knows a host only. */ -}}
{{- $host := splitList ":" (lower $one.host) | first -}}
{{- with get $hosts $host }}{{ fail (printf "installations: %s and %s have the same host %s" . $n $host) }}{{ end -}}
{{- $_ := set $hosts $host $n -}}
{{- with get $tenants $one.tenantID }}{{ fail (printf "installations: %s and %s have the same tenantID %s" . $n $one.tenantID) }}{{ end -}}
{{- $_ := set $tenants $one.tenantID $n -}}
{{- $space := include "hlidskjalf.namespace" (dict "one" $one) -}}
{{- with get $spaces $space }}{{ fail (printf "installations: %s cannot be in the namespace %s, which is that of %s" $n $space .) }}{{ end -}}
{{- $_ := set $spaces $space $n -}}
{{- $release := include "hlidskjalf.release" (dict "one" $one "root" $) -}}
{{- $own := splitList "." $release -}}
{{- $majors := sub (index $own 0 | int) (index $common 0 | int) -}}
{{- $minors := sub (index $own 1 | int) (index $common 1 | int) -}}
{{- /* Which minor release is the last of a major is known to the program only, so a step to X.0 is left to its own check. */ -}}
{{- $near := or (and (eq $majors 0) (le $minors 1) (ge $minors -1)) (and (eq $majors 1) (eq (index $own 1) "0")) (and (eq $majors -1) (eq (index $common 1) "0")) -}}
{{- if not $near }}{{ fail (printf "installations: %s has the release %s, more than one minor release from the common release %s. An upgrade goes one minor release at a time" $n $release $.Values.release) }}{{ end -}}
{{- if and $.Values.charts.path (ne $release $.Values.release) (not $one.revision) }}{{ fail (printf "installations: %s has a release of its own and the charts come from git, so it needs revision: where charts/odin of %s is" $n $release) }}{{ end -}}
{{- if and $one.revision (not $.Values.charts.path) }}{{ fail (printf "installations: %s has a revision, which is for charts from git" $n) }}{{ end -}}
{{- $products := $one.products | default dict -}}
{{- $portal := true -}}{{- if hasKey $products "draupnir" }}{{ $portal = $products.draupnir }}{{ end -}}
{{- if and (not $portal) (not $one.frontEnd) }}{{ fail (printf "installations: %s has no draupnir, so it needs frontEnd: Heimdall sends people to its pages" $n) }}{{ end -}}
{{- if and $portal $one.frontEnd }}{{ fail (printf "installations: %s has draupnir, and frontEnd is for an installation without it" $n) }}{{ end -}}
{{- if and (not $one.installed) $one.owner -}}
{{- if not (and $one.owner.email $one.owner.keyServiceWarningRead) }}{{ fail (printf "installations: the owner of %s needs email, and keyServiceWarningRead: true, which says that the owner has read that without the data or the unseal key of the key service nothing that was sealed opens again" $n) }}{{ end -}}
{{- else if and (not $one.installed) (not (dig "yggdrasil" true $products)) (not (dig "rqlite" "expectData" false ($one.values | default dict))) }}{{ fail (printf "installations: %s has no yggdrasil, so no installer in the browser: give its owner" $n) }}{{ end -}}
{{- range $where, $values := dict "common" $.Values.common (printf "the values of %s" $n) ($one.values | default dict) -}}
{{- if hasKey ($values.upgrade | default dict) "hooks" }}{{ fail (printf "%s: upgrade.hooks follows from installations[].installed. Without it an upgrade would run without its backup" $where) }}{{ end -}}
{{- if hasKey ($values.setup | default dict) "enabled" }}{{ fail (printf "%s: setup.enabled follows from installations[].owner and installed" $where) }}{{ end -}}
{{- range $product, $set := $values.products | default dict -}}
{{- if hasKey ($set | default dict) "enabled" }}{{ fail (printf "%s: products.%s.enabled is written in installations[].products" $where $product) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/* What charts/stores would refuse, said here before Argo CD meets it. */}}
{{- define "hlidskjalf.checkStores" -}}
{{- $s := .Values.stores -}}
{{- range $store, $field := dict "valkey" "nodes" "nats" "address" "clickhouse" "address" "objectStore" "address" "keyService" "address" -}}
{{- if and (not (dig $store "enabled" true $s)) (not (dig $store "outside" $field "" $s)) }}{{ fail (printf "stores.%s is off, so stores.%s.outside.%s is needed" $store $store $field) }}{{ end -}}
{{- end -}}
{{- if and (not (dig "keyService" "enabled" true $s)) (not (hasPrefix "https://" (dig "keyService" "outside" "address" "" $s))) }}{{ fail "stores.keyService.outside.address must begin with https://: the services send their tokens there" }}{{ end -}}
{{- if and (dig "objectStore" "ingress" "enabled" false $s) (not (dig "objectStore" "ingress" "host" "" $s)) }}{{ fail "stores.objectStore.ingress is on, so its host is needed" }}{{ end -}}
{{- $size := dig "nats" "storage" "50Gi" $s -}}
{{- if and (dig "nats" "enabled" true $s) (hasSuffix "Gi" $size) -}}
{{- $needed := mul (len .Values.installations) (ternary 1712324608 6846152704 (eq (dig "nats" "roomOfEach" "full" $s) "small")) -}}
{{- if gt (mul $needed 10) (mul (trimSuffix "Gi" $size | int64) 1073741824 9) }}{{ fail (printf "stores.nats.storage: %d installations need %d bytes in each node, and the queue may use nine tenths of %s" (len .Values.installations) $needed $size) }}{{ end -}}
{{- end -}}
{{- end }}

{{/* What charts/odin needs to know of the stores, as charts/stores prints it after an installation. */}}
{{- define "hlidskjalf.addresses" -}}
{{- $s := .Values.stores -}}
{{- $space := include "hlidskjalf.storesNamespace" . -}}
{{- $out := dict -}}
{{- $on := dict -}}
{{- range $p := list "valkey" "nats" "clickhouse" "objectStore" "keyService" -}}
{{- $_ := set $on $p (dig $p "enabled" true $s) -}}
{{- end -}}
{{- $_ := set $out "cache" (dict "address" (ternary (printf "stores-valkey.%s.svc:6379" $space) (dig "valkey" "outside" "nodes" "" $s | trim | splitList " " | compact | join ",") $on.valkey)) -}}
{{- $_ := set $out "queue" (dict "address" (ternary (printf "nats://stores-nats.%s.svc:4222" $space) (dig "nats" "outside" "address" "" $s) $on.nats)) -}}
{{- if eq (dig "nats" "roomOfEach" "full" $s) "small" }}{{ $_ := set $out.queue "size" "small" }}{{ end -}}
{{- $keys := dict "address" (ternary (printf "http://stores-key-service.%s.svc:8200" $space) (dig "keyService" "outside" "address" "" $s) $on.keyService) -}}
{{- if not $on.keyService }}{{ $_ := set $keys "outside" true }}{{ end -}}
{{- $_ := set $out "keyService" $keys -}}
{{- $objects := printf "http://stores-object-store.%s.svc:9000" $space -}}
{{- if not $on.objectStore }}{{ $objects = dig "objectStore" "outside" "address" "" $s }}
{{- else if dig "objectStore" "ingress" "enabled" false $s }}{{ $objects = printf "https://%s" (dig "objectStore" "ingress" "host" "" $s) }}{{ end -}}
{{- $store := dict "endpoint" $objects -}}
{{- with dig "objectStore" "region" "" $s }}{{ $_ := set $store "region" . }}{{ end -}}
{{- $_ := set $out "objectStore" $store -}}
{{- if $on.clickhouse }}{{ $_ := set $out "traceStore" (dict "endpoint" (printf "stores-clickhouse.%s.svc:9000" $space)) }}{{ end -}}
{{- toJson $out -}}
{{- end }}

{{/* The values of charts/odin for one installation. Needs root, one. */}}
{{- define "hlidskjalf.values" -}}
{{- $v := .root.Values -}}
{{- $one := .one -}}
{{- $n := $one.name -}}
{{- $release := include "hlidskjalf.release" . -}}
{{- $images := dict "registry" $v.images.registry -}}
{{- with $v.images.pullSecretName }}{{ $_ := set $images "pullSecretName" . }}{{ end -}}
{{- /* A digest wins over a tag, so an installation gets only those of its own release. */ -}}
{{- with get $v.images.digests $release }}{{ $_ := set $images "digests" (deepCopy .) }}{{ end -}}
{{- $out := dict "images" $images "stores" (include "hlidskjalf.addresses" .root | fromJson) "entry" (dict "ingress" (dict "tlsSecretName" (printf "%s-tls" $n))) -}}
{{- if $one.installed -}}
{{- /* Argo CD never says that it upgrades; an empty database is never a new installation again; nobody keeps the owner's password. */ -}}
{{- $_ := set $out "upgrade" (dict "hooks" "always") -}}
{{- $_ := set $out "rqlite" (dict "expectData" true) -}}
{{- $_ := set $out "setup" (dict "enabled" false) -}}
{{- else if $one.owner -}}
{{- $owner := dict "email" $one.owner.email "displayName" ($one.owner.displayName | default "") -}}
{{- $_ := set $out "setup" (dict "enabled" true "owner" $owner "secretName" (printf "%s-setup" $n) "keyServiceWarningRead" true "settings" dict) -}}
{{- end -}}
{{- $keep := merge (deepCopy ($one.keep | default dict)) ($v.keep | default dict) -}}
{{- $locked := dict -}}
{{- range $key, $of := dict "traceDays" (list "saga" "saga.keep.content_days") "traceFactsDays" (list "saga" "saga.keep.facts_days") "eventDays" (list "odin" "odin.events.keep_days") "fileDays" (list "huginn" "huginn.files.keep_days") "jobDays" (list "huginn" "huginn.jobs.expire_days") "versionDays" (list "muninn" "muninn.versions.keep_days") -}}
{{- if and (hasKey $keep $key) (dig (first $of) true ($one.products | default dict)) }}{{ $_ := set $locked (last $of) (get $keep $key) }}{{ end -}}
{{- end -}}
{{- if $locked }}{{ $_ := set $out "lockedSettings" $locked }}{{ end -}}
{{- with $keep.backupDays }}{{ $_ := set $out "rqlite" (merge (dict "keepDays" .) ($out.rqlite | default dict)) }}{{ end -}}
{{- with $one.objectStore }}{{ $_ := set $out.stores "objectStore" (merge (deepCopy .) $out.stores.objectStore) }}{{ end -}}
{{- include "hlidskjalf.over" (dict "into" $out "from" (deepCopy $v.common)) -}}
{{- include "hlidskjalf.over" (dict "into" $out "from" (deepCopy ($one.values | default dict))) -}}
{{- if $one.installed }}{{ $_ := set $out.setup "enabled" false }}{{ end -}}
{{- if and $out.setup (dig "setup" "enabled" false $out) -}}
{{- /* What `odin setup` cannot do without, unless a person gave it. */ -}}
{{- $needed := dict "odin.brand.name" $n -}}
{{- if dig "saga" true ($one.products | default dict) }}{{ $_ := set $needed "saga.capture" "facts" }}{{ end -}}
{{- range $key, $value := $needed -}}
{{- if not (or (hasKey $out.setup.settings $key) (hasKey ($out.lockedSettings | default dict) $key)) }}{{ $_ := set $out.setup.settings $key $value }}{{ end -}}
{{- end -}}
{{- end -}}
{{- $identity := dict "name" $n "baseURL" (printf "https://%s" $one.host) "tenantID" $one.tenantID "release" $release "secretName" (printf "%s-odin" $n) -}}
{{- with $one.frontEnd }}{{ $_ := set $identity "frontEnd" (dict "address" .) }}{{ end -}}
{{- range $product, $on := $one.products | default dict -}}
{{- $_ := set $identity "products" (get $identity "products" | default dict) -}}
{{- $_ := set $identity.products $product (dict "enabled" $on) -}}
{{- end -}}
{{- include "hlidskjalf.over" (dict "into" $out "from" $identity) -}}
{{- if and (not (dig "objectStore" "enabled" true $v.stores)) (not (dig "objectStore" "outside" "prepare" false $v.stores)) (not (dig "stores" "objectStore" "accessKey" "" $out)) }}{{ fail (printf "%s: stores.objectStore is off, so this installation needs a bucket and a key of your own store: give objectStore.bucket and objectStore.accessKey in its entry, and the secret key in the Secret %s-odin as object-store-secret-key" $n $n) }}{{ end -}}
{{- if and (dig "setup" "enabled" false $out) (not (dig "stores" "traceStore" "endpoint" "" $out)) }}{{ fail (printf "%s: stores.clickhouse is off, so its native address, host:port, is needed in common.stores.traceStore.endpoint" $n) }}{{ end -}}
{{- toJson $out -}}
{{- end }}

{{/* The values of charts/stores. */}}
{{- define "hlidskjalf.storesValues" -}}
{{- $out := omit (deepCopy .Values.stores) "namespace" -}}
{{- with (.Values.keep | default dict).logDays }}{{ $_ := set $out "clickhouse" (merge ($out.clickhouse | default dict) (dict "logDays" .)) }}{{ end -}}
{{- $list := list -}}
{{- range $one := .Values.installations -}}
{{- $entry := dict "name" $one.name "secretName" (printf "%s-odin" $one.name) -}}
{{- /* Only where it differs: charts/stores takes the name by itself. */ -}}
{{- $space := include "hlidskjalf.namespace" (dict "one" $one) -}}
{{- if ne $space $one.name }}{{ $_ := set $entry "namespace" $space }}{{ end -}}
{{- if $one.grafana }}{{ $_ := set $entry "grafana" true }}{{ end -}}
{{- $list = append $list $entry -}}
{{- end -}}
{{- $_ := set $out "installations" $list -}}
{{- toJson $out -}}
{{- end }}

{{/* One Application. Needs root, name, wave, chart, version, namespace, releaseName, values (as JSON). */}}
{{- define "hlidskjalf.application" -}}
{{- $v := .root.Values -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ .name }}
  namespace: {{ .root.Release.Namespace }}
  labels:
    app.kubernetes.io/part-of: odin
    app.kubernetes.io/managed-by: {{ .root.Release.Service }}
    helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version }}
  annotations:
    argocd.argoproj.io/sync-wave: {{ .wave | quote }}
  # No finalizer, on purpose: when this Application goes, everything it installed stays.
spec:
  project: {{ $v.argocd.project }}
  source:
    {{- if $v.charts.path }}
    repoURL: {{ $v.charts.repoURL }}
    path: {{ trimSuffix "/" $v.charts.path }}/{{ .chart }}
    targetRevision: {{ .revision | default $v.charts.revision | quote }}
    {{- else }}
    repoURL: {{ trimPrefix "oci://" $v.charts.repoURL }}
    chart: {{ .chart }}
    targetRevision: {{ .version | quote }}
    {{- end }}
    helm:
      releaseName: {{ .releaseName }}
      # A text, not `valuesObject`: Argo CD 2.9 cannot store a new status once the content of that one has changed.
      values: |
        {{- .values | fromJson | toYaml | nindent 8 }}
  destination:
    server: {{ $v.argocd.server }}
    namespace: {{ .namespace }}
  syncPolicy:
    {{- if $v.argocd.automated }}
    # No selfHeal: a person stops the services by hand to load a backup.
    automated: {prune: true, selfHeal: false}
    retry: {limit: 5, backoff: {duration: 30s, factor: 2, maxDuration: 10m}}
    {{- end }}
    syncOptions: [CreateNamespace=true]
{{- end }}
