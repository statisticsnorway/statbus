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
{{- $v := .root.Values -}}
{{- $profile := default (default "RuntimeDefault" $v.appArmorProfile) (index (default dict $v.appArmorProfiles) .name) }}
# The container runtime's own AppArmor and seccomp profiles. Unconfined
# lets a node's path-attached profiles apply instead (Ubuntu 26.04's
# "tinyproxy" profile denied the egress filter file, task wmjjy4).
# appArmorProfiles.<name> overrides it per component.
securityContext:
  appArmorProfile: {type: {{ $profile }}}
  seccompProfile: {type: RuntimeDefault}
{{- with $v.imagePullSecrets }}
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

{{- /* The egress proxy's settings (templates/egress.yaml, task wmjjy4). */ -}}
{{- define "statbus.egress" -}}
{{- $e := default dict .Values.egressProxy -}}
enabled: {{ eq (toString $e.enabled) "true" }}
extraHosts: {{ default list $e.extraHosts | toJson }}
upgraderEgress: {{ default list $e.upgraderEgress | toJson }}
{{- end }}

{{- /* Proxy environment for a pod when egressProxy.enabled. NO_PROXY keeps
in-cluster names, the Kube API (service env var, expanded by the kubelet)
and the site registry direct; only the egress pod leaves the cluster. */ -}}
{{- define "statbus.egressEnv" -}}
{{- if (include "statbus.egress" . | fromYaml).enabled }}
- {name: HTTPS_PROXY, value: "http://egress:8888"}
- {name: https_proxy, value: "http://egress:8888"}
- {name: NO_PROXY, value: {{ include "statbus.noProxy" . | quote }}}
- {name: no_proxy, value: {{ include "statbus.noProxy" . | quote }}}
# Node's fetch (app) reads the proxy variables only with this set.
- {name: NODE_USE_ENV_PROXY, value: "1"}
{{- end }}
{{- end }}

{{- define "statbus.noProxy" -}}
{{- $registryHost := (splitList "/" (default "ghcr.io/statisticsnorway" .Values.registry)) | first -}}
localhost,127.0.0.1,.svc,.cluster.local,db,rest,app,worker,proxy,proxy-internal,egress,$(KUBERNETES_SERVICE_HOST),{{ $registryHost }}
{{- end }}

{{- /* PostgREST's image (docker.io), through dockerHubRegistry when set: a
mirror path such as a Harbor proxy-cache project for docker.io (task
wmjjy4), e.g. harbor.example.org/dockerhub -> .../dockerhub/postgrest/postgrest:v12. */ -}}
{{- define "statbus.postgrestImage" -}}
{{- $img := required "postgrestImage is required (sb k8s seal writes it from docker-compose.rest.yml)" .Values.postgrestImage -}}
{{- with .Values.dockerHubRegistry -}}
{{ . }}/{{ trimPrefix "docker.io/" $img }}
{{- else -}}
{{ $img }}
{{- end }}
{{- end }}
