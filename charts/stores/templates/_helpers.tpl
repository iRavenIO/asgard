{{- define "stores.labels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/part-of: odin-stores
{{- end }}

{{- define "stores.meta" -}}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version }}
{{ include "stores.labels" . }}
{{- end }}

{{/* What every pod has: no root, and the machines of the values. Needs root, name, user. */}}
{{- define "stores.pod" -}}
automountServiceAccountToken: false
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: {{ .user }}
  runAsGroup: {{ .user }}
  fsGroup: {{ .user }}
  fsGroupChangePolicy: OnRootMismatch
  seccompProfile: {type: RuntimeDefault}
{{- with .root.Values.pullSecretName }}
imagePullSecrets: [{name: {{ . }}}]
{{- end }}
{{- with .root.Values.scheduling.nodeSelector }}
nodeSelector: {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .root.Values.scheduling.tolerations }}
tolerations: {{- toYaml . | nindent 2 }}
{{- end }}
affinity:
  podAntiAffinity:
    {{- if .root.Values.scheduling.apart }}
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname
        labelSelector: {matchLabels: {app.kubernetes.io/name: {{ .name }}, app.kubernetes.io/instance: {{ .root.Release.Name }}}}
    {{- else }}
    preferredDuringSchedulingIgnoredDuringExecution:
      - weight: 100
        podAffinityTerm:
          topologyKey: kubernetes.io/hostname
          labelSelector: {matchLabels: {app.kubernetes.io/name: {{ .name }}, app.kubernetes.io/instance: {{ .root.Release.Name }}}}
    {{- end }}
{{- end }}

{{- define "stores.container" -}}
securityContext:
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities: {drop: [ALL]}
{{- end }}

{{/* What the streams of one installation reserve: RoomNeeded and the size "small" of odin/pkg/queue. */}}
{{- define "stores.queueRoom" -}}{{ ternary 1695547392 6779043840 (eq .Values.nats.roomOfEach "small") }}{{- end }}

{{- define "stores.claim" -}}
volumeClaimTemplates:
  - metadata: {name: data}
    spec:
      accessModes: [ReadWriteOnce]
      {{- with .root.Values.storageClass }}
      storageClassName: {{ . }}
      {{- end }}
      resources: {requests: {storage: {{ .size }}}}
{{- end }}

{{/* host:port of every node of the cache. */}}
{{- define "stores.valkeyNodes" -}}
{{- if .Values.valkey.enabled -}}
{{- $out := list -}}
{{- range $n := until (int (mul .Values.valkey.primaries (add1 .Values.valkey.replicasOfEach))) -}}
{{- $out = append $out (printf "%s-valkey-%d.%s.svc:6379" $.Release.Name $n $.Release.Namespace) -}}
{{- end -}}
{{- join " " $out -}}
{{- else -}}{{ .Values.valkey.outside.nodes }}{{- end -}}
{{- end }}

{{- define "stores.objectStoreAddress" -}}
{{- if .Values.objectStore.enabled -}}http://{{ .Release.Name }}-object-store.{{ .Release.Namespace }}.svc:9000
{{- else -}}{{ trimSuffix "/" .Values.objectStore.outside.address }}{{- end -}}
{{- end }}

{{- define "stores.clickhouseAddress" -}}
{{- if .Values.clickhouse.enabled -}}http://{{ .Release.Name }}-clickhouse.{{ .Release.Namespace }}.svc:8123
{{- else -}}{{ trimSuffix "/" .Values.clickhouse.outside.address }}{{- end -}}
{{- end }}

{{- define "stores.keyServiceAddress" -}}
{{- if .Values.keyService.enabled -}}http://{{ .Release.Name }}-key-service.{{ .Release.Namespace }}.svc:8200
{{- else -}}{{ trimSuffix "/" .Values.keyService.outside.address }}{{- end -}}
{{- end }}

{{- define "stores.names" -}}
{{- $names := list -}}
{{- range .Values.installations -}}{{- $names = append $names .name -}}{{- end -}}
{{- join " " $names -}}
{{- end }}

{{/* Stops an installation with values that the schema cannot judge. */}}
{{- define "stores.check" -}}
{{- $seen := dict -}}
{{- range .Values.installations -}}
{{- if hasKey $seen .name }}{{ fail (printf "installations: the name %s is there twice" .name) }}{{ end -}}
{{- $_ := set $seen .name true -}}
{{- if and (not $.Values.clickhouse.enabled) (eq .name $.Values.clickhouse.outside.adminUser) }}{{ fail (printf "installations: %s is the administrator of the trace store, which an installation must not be" .name) }}{{ end -}}
{{- end -}}
{{- range $store, $field := dict "valkey" "nodes" "nats" "address" "clickhouse" "address" "objectStore" "address" "keyService" "address" -}}
{{- $s := index $.Values $store -}}
{{- if and (not $s.enabled) (not (index $s.outside $field)) }}{{ fail (printf "%s is off, so %s.outside.%s is needed" $store $store $field) }}{{ end -}}
{{- if and $s.enabled $s.outside.prepare }}{{ fail (printf "%s.outside.prepare is for a store that is off" $store) }}{{ end -}}
{{- end -}}
{{- if .Values.nats.enabled -}}
{{- $needed := mul (len .Values.installations) (include "stores.queueRoom" . | int64) -}}
{{- $size := .Values.nats.storage -}}
{{- if hasSuffix "Gi" $size -}}
{{- /* The server may use nine tenths of the volume (nats.yaml). */ -}}
{{- if gt (mul $needed 10) (mul (trimSuffix "Gi" $size | int64) 1073741824 9) }}{{ fail (printf "nats.storage: %d installations need %d bytes in each node, and the queue may use nine tenths of %s" (len .Values.installations) $needed $size) }}{{ end -}}
{{- end -}}
{{- end -}}
{{- end }}
