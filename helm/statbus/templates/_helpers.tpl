{{- /*
Every value has its default here, in the templates, not only in
values.yaml. Flux's HelmRelease `valuesFiles` replaces the chart's
values.yaml instead of layering on it (design sheet, lock-in point 1), so a
site's values file that names only commitShort must still render. values.yaml
documents the same defaults for people.
*/ -}}

{{- /* Each StatBus image at its service's own version: <name>CommitShort
when the upgrader recreated that service on its own (a database started at
the target before the rest, as Compose's `up --no-deps db`), else the
site's commitShort. */ -}}
{{- define "statbus.image" -}}
{{ default "ghcr.io/statisticsnorway" .root.Values.registry }}/statbus-{{ .name }}:{{ default (required "commitShort is required" .root.Values.commitShort) (index .root.Values (printf "%sCommitShort" .name)) }}
{{- end }}

{{- define "statbus.pullPolicy" -}}
{{ default "IfNotPresent" .Values.imagePullPolicy }}
{{- end }}

{{- /* The pod's settings version: <name>Settings, the resourceVersion of its
Secret statbus-env-<name> that the upgrader wrote when it recreated the
service (cli/internal/k8s writeSettings). A change replaces the pods, as
Compose recreates a container whose environment changed. */ -}}
{{- define "statbus.settingsAnnotation" -}}
annotations:
  statbus/settings: {{ index .root.Values (printf "%sSettings" .name) | default "" | quote }}
{{- end }}

{{- /* Compose's "depends_on: db: condition: service_healthy" for a db
client (rest, app, worker): its pod starts its container only once the db
answers the same pg_isready the db's health check runs. Without it, a first
install starts the clients beside a db that is not there yet, and rest's
first connection hangs past its liveness budget (task y5pyp5). -t bounds
each attempt, as compose's health check timeout does. */ -}}
{{- define "statbus.afterDb" -}}
initContainers:
  - name: wait-for-db
    image: {{ include "statbus.image" (dict "root" . "name" "db") }}
    imagePullPolicy: {{ include "statbus.pullPolicy" . }}
    command: ["sh", "-c", "until pg_isready -h db -p 5432 -t 5 -q; do sleep 2; done"]
{{- end }}

{{- /* Pod-level settings every StatBus pod shares: Linux nodes, the
runtime's security profiles, and registry credentials for a site registry
that needs them (L9: the registry is the site's). */ -}}
{{- define "statbus.podCommon" -}}
{{- $v := .root.Values -}}
{{- $profile := default (default "RuntimeDefault" $v.appArmorProfile) (index (default dict $v.appArmorProfiles) .name) }}
# Linux nodes only: every StatBus image is a Linux image, and a cluster may
# also have Windows nodes for other applications, where it cannot start.
nodeSelector:
  kubernetes.io/os: linux
# The container runtime's own AppArmor and seccomp profiles. Unconfined
# lets a node's path-attached profiles apply instead (Ubuntu 26.04's
# "tinyproxy" profile denied the egress filter file, task wmjjy4).
# appArmorProfiles.<name> overrides it per component.
securityContext:
  appArmorProfile: {type: {{ $profile }}}
  seccompProfile: {type: RuntimeDefault}
{{- with .fsGroup }}
  # The pod's volumes are writable by its user's group. Set once on a
  # volume's root (OnRootMismatch), so files another pod owns there, such
  # as pgdata/, keep their owner and mode.
  fsGroup: {{ . }}
  fsGroupChangePolicy: OnRootMismatch
{{- end }}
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

{{- /* The upgrader's image is its version's statbus-upgrader by digest
(upgraderDigest), so a release whose frame did not change leaves the pod
in place (doc/design/k8s-host-pod.md, Names). */ -}}
{{- define "statbus.upgraderImage" -}}
{{ default "ghcr.io/statisticsnorway" .Values.registry }}/statbus-upgrader@{{ required "upgraderDigest is required (sb k8s seal writes it)" .Values.upgraderDigest }}
{{- end }}

{{- define "statbus.upgrader" -}}
{{- $u := default dict .Values.upgrader -}}
homeStorage: {{ default "5Gi" $u.homeStorage }}
maintenanceStorage: {{ default "1Gi" $u.maintenanceStorage }}
statbusRepository: {{ default "https://github.com/statisticsnorway/statbus.git" $u.statbusRepository | quote }}
repo: {{ required "upgrader.repo is required" $u.repo | quote }}
gitops: {{ default "argocd" $u.gitops | quote }}
siteURL: {{ required "upgrader.siteURL is required" $u.siteURL | quote }}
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
snapshotsStorage: {{ default "40Gi" $d.snapshotsStorage }}
backupsStorage: {{ default "40Gi" $d.backupsStorage }}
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

{{- /* The host of upgrader.statbusRepository, the one Git remote the site
fetches StatBus from (https://host/..., ssh://user@host:port/..., or
user@host:path). The egress proxy allows GitHub only when this is
github.com: a site with its own mirror reaches nothing on github.com
(task cdmzy6), and an https mirror outside the cluster is allowed in its
place. */ -}}
{{- define "statbus.repositoryHost" -}}
{{- $r := (include "statbus.upgrader" . | fromYaml).statbusRepository -}}
{{- $r = regexReplaceAll "^[a-z+]+://" $r "" -}}
{{- $r = regexReplaceAll "^[^@/]*@" $r "" -}}
{{- regexFind "^[^/:]+" $r | lower -}}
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
