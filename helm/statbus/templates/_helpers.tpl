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

{{- /* replicas of a service: running.<name> in the site values, the
named on/off switch the upgrader commits (owner decision 2026-12-02,
option A). Absent means on. */ -}}
{{- define "statbus.replicas" -}}
{{- $r := default dict .root.Values.running -}}
{{- if eq (toString (index $r .name)) "false" }}0{{ else }}1{{ end }}
{{- end }}

{{- /* The upgrader's image follows commitShort, except while a rollback is
led by the newer upgrader (upgraderVersion, set and cleared by it). */ -}}
{{- define "statbus.upgraderImage" -}}
{{ default "ghcr.io/statisticsnorway" .Values.registry }}/statbus-db:{{ default (required "commitShort is required" .Values.commitShort) .Values.upgraderVersion }}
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
memory: {{ default "8Gi" $d.memory }}
{{- end }}

{{/* db.memory as DB_MEM_LIMIT: 8Gi -> 8G (sb's unit, 1024-based like Gi). */}}
{{- define "statbus.dbMemLimit" -}}
{{- $m := (include "statbus.db" . | fromYaml).memory | toString -}}
{{- if not (regexMatch "^[1-9][0-9]*(Gi|Mi)$" $m) -}}
{{- fail (printf "db.memory %q: give whole Gi or Mi, e.g. 8Gi or 12Gi" $m) -}}
{{- end -}}
{{- trimSuffix "i" $m -}}
{{- end }}

{{- define "statbus.proxy" -}}
{{- $p := default dict .Values.proxy -}}
serviceType: {{ default "LoadBalancer" $p.serviceType }}
dataStorage: {{ default "1Gi" $p.dataStorage }}
{{- end }}
