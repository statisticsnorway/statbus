{{- /*
Every value has its default here, in the templates, not only in
values.yaml. Flux's HelmRelease `valuesFiles` replaces the chart's
values.yaml instead of layering on it (design sheet, lock-in point 1), so a
site's values file that names only commitShort must still render. values.yaml
documents the same defaults for people.
*/ -}}

{{- define "statbus.image" -}}
{{ default "ghcr.io/statisticsnorway" .root.Values.registry }}/statbus-{{ .name }}:{{ required "commitShort is required" .root.Values.commitShort }}
{{- end }}

{{- define "statbus.pullPolicy" -}}
{{ default "IfNotPresent" .Values.imagePullPolicy }}
{{- end }}

{{- /* Pod-level settings every StatBus pod shares: registry credentials
for a site registry that needs them (L9: the registry is the site's). */ -}}
{{- define "statbus.podCommon" -}}
{{- with .Values.appArmorProfile }}
securityContext:
  appArmorProfile: {type: {{ . }}}
{{- end }}
{{- with .Values.imagePullSecrets }}
imagePullSecrets:
{{- range . }}
  - name: {{ . }}
{{- end }}
{{- end }}
{{- end }}

{{- define "statbus.labels" -}}
app.kubernetes.io/part-of: statbus
app.kubernetes.io/component: {{ .name }}
{{- end }}

{{- define "statbus.db" -}}
{{- $d := default dict .Values.db -}}
storage: {{ default "20Gi" $d.storage }}
storageClass: {{ default "" $d.storageClass | quote }}
shmSize: {{ default "1Gi" $d.shmSize }}
backupStorage: {{ default "40Gi" $d.backupStorage }}
{{- end }}

{{- define "statbus.proxy" -}}
{{- $p := default dict .Values.proxy -}}
serviceType: {{ default "LoadBalancer" $p.serviceType }}
dataStorage: {{ default "1Gi" $p.dataStorage }}
{{- end }}
