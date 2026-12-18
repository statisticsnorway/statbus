# StatBus on Kubernetes

StatBus runs on Kubernetes from the Helm chart `helm/statbus`, deployed by a
GitOps tool (Argo CD or Flux) from a **site repository**. Docker Compose stays
the standalone runtime; both run the same images and the same generated
configuration (design: [doc/design/kubernetes-helm-argo.md](design/kubernetes-helm-argo.md)).

Supported stacks: k3s with Flux, and k3s 1.37 with Argo CD 3.3 and Traefik.
Others on request.

## What runs

| Compose service | Kubernetes object | Notes |
|---|---|---|
| db | StatefulSet `db` (PVC `db-data`) | PostgreSQL itself is the main process; the same image as Compose, its server files from the upgrader's checkout; follows the upgrader pod's node |
| (host) | Deployment `statbus-upgrader` (PVCs `upgrader-home`, `db-data`, `db-snapshots`) | the counterpart of a server's host ([design](design/k8s-host-pod.md)): the checkout `~/statbus` and its `./sb`, the upgrader's unit under a small supervisor. Never switched off; installs at its first start and runs each upgrade |
| rest | Deployment `rest` | PostgREST image taken from `docker-compose.rest.yml` |
| app | Deployment `app` | |
| worker | Deployment `worker` | |
| proxy | Deployment `proxy`, Service `proxy` (80, 443, 5432) | Caddy holds the TLS certificate |

Each workload's environment is exactly the environment Compose gives that
service, in Secret `statbus-env-<service>`. No configuration is typed into
the chart.

## Inputs a site provides

There is no `.env` on any host. A site keeps these, and only these:

| What | Where | Secret |
|---|---|---|
| `.env.config` (domain, slot code, mode, memory) | operator's checkout, input to `sb config generate` | no |
| `.env.credentials` (generated passwords, `JWT_SECRET`) | same | yes |
| `.users.yml` (first users) | same | yes |
| TLS certificate and key, when not using Let's Encrypt | `TLS_CERT_FILE`/`TLS_KEY_FILE` in `.env.config` | key yes |
| age key pair | public key in the site repository's `.sops.yaml`; private key with the operator (and in the cluster for Flux) | private yes |

`sb config generate` turns them into `.env` and `caddy/config/`; `sb k8s
seal` turns those into the site repository. Secrets in the site repository
are SOPS-encrypted; only the age private key opens them.

The sealed Secrets are what the cluster starts with. From then on the
upgrader pod's checkout holds the site's `.env`, as a server does: whenever
the upgrader recreates a service (an upgrade, a rollback, `./sb install` in
the pod) it first writes that service's Secret `statbus-env-<service>` from
the checkout's `.env`, as Compose recreates a container from `.env`, so a
setting a new version adds reaches its pods in the same upgrade.

## Site repository

The operator provides the site repository: an empty Git repository on the
site's own Git host (GitLab, Gitea, any host that serves Git over SSH), and
a deploy key with write access to it. StatBus installs no Git server. Give
the install three inputs, the same for every Git host:

| Input | What |
|---|---|
| `STATBUS_SITE_REPO_URL` | the repository's SSH URL as the cluster reaches it |
| `STATBUS_SITE_DEPLOY_KEY` | the deploy key's private key file (write access: the upgrader commits each upgrade) |
| `STATBUS_SITE_KNOWN_HOSTS` | a known_hosts file with the Git host's key |

The GitOps tool reads the repository with the deploy key; the upgrader
pushes to it with the same key (Secret `statbus-site-deploy-key`).

```
values-site.yaml          commitShort (the version) and the site's chart values
chart/                    helm/statbus of that version (sb k8s seal copies it)
objects/*.json            ConfigMaps (Caddy, maintenance page); PostgreSQL's files are the checkout's, as in Compose
objects/*.sops.json       Secrets, SOPS-encrypted for the age recipient
.sops.yaml                the age recipient
```

Chart values a site may set in `values-site.yaml` (defaults and comments
in `helm/statbus/values.yaml`): `registry`, `dockerHubRegistry`,
`imagePullSecrets`, `registryCA`, `imagePullPolicy`, `appArmorProfile`,
`appArmorProfiles`, `db.memory`, `db.storage`, `db.storageClass`,
`db.shmSize`, `db.backupStorage`, `proxy.serviceType`, `proxy.dataStorage`,
`upgrader` (`repo`, `gitops`, `siteURL`, `version`, `homeStorage`,
`statbusRepository`), `traefikPassthrough`
(Traefik in front, with `proxy.serviceType: ClusterIP`), `egressProxy`.
`commitShort` and `postgrestImage` are written by `sb k8s seal`.

AppArmor: every StatBus pod runs under the container runtime's profiles
(`RuntimeDefault` for AppArmor and seccomp). On nodes where containerd's
AppArmor profile is stacked with `unconfined` (seen on Ubuntu 26.04.1,
kernel 7.0.0-44, k3s v1.37.2 with containerd 2.3.7), signals between
processes of one container are denied (https://github.com/containerd/containerd/issues/14485): PostgreSQL
hangs at its first start, the upgrader's rsync backup deadlocks, and
dumb-init cannot pass a stop to the app and worker. Check a node before installing, as root on it:
`journalctl -k | grep 'apparmor="DENIED" operation="signal"' | grep 'cri-containerd'`.
Any line means: set
`appArmorProfiles: {db: Unconfined, upgrader: Unconfined, app: Unconfined, worker: Unconfined}`
in `values-site.yaml` (the pods whose processes signal each other; see
`helm/statbus/values.yaml`). Proxy and egress keep `RuntimeDefault`. Leave the global `appArmorProfile` alone: `Unconfined`
lets the node's own path-attached profiles confine programs in containers
(Ubuntu's `tinyproxy` profile breaks the egress proxy).

Database memory: `db.memory` in `values-site.yaml` (default `8Gi`, the
minimum; `12Gi` recommended for production, as a 16 GB server gives the
database 12G). It is the db pod's memory request and limit, and PostgreSQL
sizes itself from the same number at start (`sb db memory-env`: shared_buffers
1/4, effective_cache_size 3/4, as on a server). Whole `Gi` or `Mi` only.
`DB_MEM_LIMIT` in `.env.config` has no effect on Kubernetes. Check:
`kubectl -n statbus get pod db-0 -o jsonpath='{.spec.containers[0].resources}'`
and `kubectl -n statbus exec db-0 -- psql -U postgres -Atc 'SHOW shared_buffers'`.

## Install

1. Generate the configuration in a StatBus checkout of the version to run.
   With your own certificate (TLS behind Traefik, no Let's Encrypt), place
   it first; `--files-only` because this checkout runs no Caddy:

   ```sh
   ./sb cert install --files-only fullchain.pem privkey.pem   # own certificate only
   ./sb config generate
   ```

2. Create the site repository and seal the objects into it:

   ```sh
   git init site && ./sb k8s seal site --age age1... --version <commit_short>
   (cd site && git add -A && git commit -m "StatBus <commit_short>" && git push)
   ```

3. Apply the Secrets and ConfigMaps (decrypted on the operator's machine,
   never written to disk in plaintext):

   ```sh
   SOPS_AGE_KEY_FILE=~/age.key ./sb k8s apply site -n statbus
   ```

   Then the Secrets the site repository does not carry, in the namespace:

   ```sh
   # The upgrader's push access to the site repository.
   kubectl -n statbus create secret generic statbus-site-deploy-key \
     --from-file=identity=deploy_key --from-file=known_hosts=known_hosts
   # Only with a site registry (values registry/imagePullSecrets/registryCA):
   kubectl -n statbus create secret docker-registry statbus-registry \
     --docker-server=harbor.example.org --docker-username='robot$statbus' --docker-password=...
   kubectl -n statbus create configmap statbus-registry-ca --from-file=ca.crt=registry-ca.crt
   ```

4. Point the GitOps tool at the site repository, path `chart`, values file
   `../values-site.yaml` (Argo CD `helm.valueFiles`, Flux HelmRelease
   `valuesFiles`). These objects live in the tool's namespace: with
   namespace-only rights, the cluster administrator applies them. For Argo
   CD: [`ops/k8s/argocd-site.yaml`](../ops/k8s/argocd-site.yaml) (the
   Application, with the repository credentials and host key it names). It deploys the `statbus-upgrader` pod and db; the
   pod's first start clones the site's version into `~/statbus`, fetches
   its `./sb` and runs `./sb install` there, as `install.sh` does on a
   server: the database at this version, users, services, then the
   upgrader's unit. The site answers when it is done.

5. Grant the upgrader: `./sb k8s grants --gitops argocd` (or `flux`)
   `-n <namespace>`. The grant is get and patch on the site's one GitOps
   object, in the tool's namespace, so the upgrader can ask for a refresh
   after each push and end a stuck sync. When your credentials may create
   Roles there (`kubectl auth can-i create roles -n argocd`), it is
   applied; otherwise it is written to `statbus-upgrader-grant.yaml`:
   give that file to the cluster administrator. Upgrades work without it:
   the upgrader logs "No grant on the GitOps object" once, waits for the
   tool's own poll (Argo CD about 3 minutes, Flux the GitRepository
   interval), and judges what was applied from the site's own workloads.

   Argo CD global sync timeout: `controller.sync.timeout.seconds` in
   ConfigMap `argocd-cmd-params-cm` (namespace argocd; the application
   controller reads it as `ARGOCD_APPLICATION_CONTROLLER_SYNC_TIMEOUT`;
   unset or `0` means none). It is not `timeout.reconciliation` in
   `argocd-cm`, which is the repository poll interval. Without it, a sync
   that waits on a resource that never becomes healthy runs until the
   upgrader ends it, which needs the grant. `sb k8s grants` reads it and,
   when unset, prints the setting to add, e.g.
   `kubectl -n argocd patch configmap argocd-cmd-params-cm --type merge -p '{"data":{"controller.sync.timeout.seconds":"3600"}}'`
   followed by `kubectl -n argocd rollout restart statefulset argocd-application-controller`.
   It must exceed the longest migration.

## Namespace-only access

The cluster team's part is one page to hand them: [what we need from the cluster team](kubernetes-cluster-admin.md).

A site administrator with the `admin` role in one namespace can install and
run StatBus (verified on k3s, rehearsal 2026-12-03 with a ServiceAccount
kubeconfig; [`ops/k8s/namespace-admin-kubeconfig.sh`](../ops/k8s/namespace-admin-kubeconfig.sh)
makes one). The cluster administrator does, once: the GitOps tool's objects
for the site (Install step 4), the node prerequisites (registry trust,
AppArmor check), the Kube API address for `egressProxy.upgraderEgress`,
and grants up to three things (the Traefik routes Role only when the site
administrator applies the chart directly; under Argo CD or Flux the tool's
controller creates the routes, as the rehearsal showed): Traefik route objects in the namespace
([`ops/k8s/namespace-site-grants.yaml`](../ops/k8s/namespace-site-grants.yaml)),
the Traefik `postgres` entrypoint
([`ops/k8s/traefik-postgres-entrypoint.yaml`](../ops/k8s/traefik-postgres-entrypoint.yaml)),
and the upgrader's grant on the one GitOps object
(`sb k8s grants` writes it; source
[`cli/internal/k8s/grants/`](../cli/internal/k8s/grants/)).
`sb k8s apply -n <namespace>` places the site's objects in that namespace.

## Restricted outbound traffic (egress proxy)

Optional: `egressProxy.enabled: true` in `values-site.yaml`. The chart then
runs pod `egress` (tinyproxy, image `statbus-egress`) and NetworkPolicies:

- every StatBus pod reaches only pods of its namespace and cluster DNS;
- only the `egress` pod leaves the cluster, on TCP 443, and it tunnels HTTPS
  (CONNECT, no TLS interception) to the allowed hosts only, logging every
  refusal;
- the upgrader additionally reaches what `egressProxy.upgraderEgress` lists
  (NetworkPolicy egress rules by address): the Kube API, the site repository
  and the registry. Required with the upgrader. The Kube API's address
  and port come from the cluster administrator
  (`kubectl get endpoints kubernetes -n default`, which namespace-only
  rights cannot read); allow the `kubernetes` Service address
  (`$KUBERNETES_SERVICE_HOST`, port 443) too.

App, worker, proxy and upgrader get `HTTPS_PROXY=http://egress:8888`;
`NO_PROXY` keeps in-cluster names, the Kube API and the registry host
direct. Image pulls are the nodes' (containerd), not the pods', and are not
affected. The NetworkPolicies need a network plugin that enforces them (k3s
does; check yours).

Outbound hosts per component:

| Component | Host | Why | Path |
|---|---|---|---|
| upgrader | `api.github.com`, `github.com`, `codeload.github.com` | release list, chart and version files | egress proxy |
| upgrader | site repository (e.g. your GitLab) | upgrade commits | direct, `upgraderEgress` |
| upgrader | registry (`registry` value, e.g. Harbor or `ghcr.io`) | preflight: the target's images exist | direct, `upgraderEgress` |
| upgrader | Kube API | refresh and watch the GitOps tool | direct, `upgraderEgress` |
| app, worker | `statbus.org` and subdomains | opt-in error reports and telemetry, never data | egress proxy |
| proxy (Caddy) | `acme-v02.api.letsencrypt.org` | Let's Encrypt certificates, only without your own certificate | egress proxy, add to `egressProxy.extraHosts` |
| nodes | registry, `docker.io` (PostgREST) | image pulls | node network, outside the chart |

More hosts: `egressProxy.extraHosts: [host.example.org, "*.example.org"]`.

Verify it yourself (namespace `statbus`):

```sh
# Allowed, through the proxy: prints a GitHub zen line.
kubectl -n statbus exec deploy/statbus-upgrader -- curl -sS https://api.github.com/zen
# Refused by the proxy (403 to CONNECT), and logged:
kubectl -n statbus exec deploy/statbus-upgrader -- curl -sS -o /dev/null -w '%{http_code}\n' https://example.com/
kubectl -n statbus logs deploy/egress | grep 'refused'
# No direct way out, bypassing the proxy: the connection is refused or times out.
kubectl -n statbus exec deploy/statbus-upgrader -- curl -sS --noproxy '*' -m 10 https://example.com/
kubectl -n statbus exec deploy/app -- node -e 'require("net").connect({host:"example.com",port:443,timeout:8000}).on("connect",()=>{console.log("OPEN: not restricted");process.exit()}).on("error",e=>{console.log("blocked",e.code);process.exit()}).on("timeout",()=>{console.log("blocked, timeout");process.exit()})'
```

## Registry mirror (Harbor proxy cache)

Nodes pull StatBus's images from `ghcr.io/statisticsnorway` and PostgREST's
from Docker Hub. A site without internet on its nodes pulls them through its
own registry instead, with a proxy cache per upstream. In Harbor:

1. Registries: add an endpoint of type GitHub GHCR (`https://ghcr.io`) and
   one of type Docker Hub.
2. Projects: create `ghcr` and `dockerhub`, each with Proxy Cache on and
   the matching endpoint.
3. A robot account with pull rights on both projects.
4. Nodes trust Harbor's certificate (containerd; on k3s
   `/etc/rancher/k3s/registries.yaml` `configs.<host>.tls.ca_file`).

Then in `values-site.yaml`:

```yaml
registry: harbor.example.org/ghcr/statisticsnorway
dockerHubRegistry: harbor.example.org/dockerhub
imagePullSecrets: [statbus-registry]
```

and the pull secret, once:
`kubectl -n statbus create secret docker-registry statbus-registry --docker-server=harbor.example.org --docker-username='robot$statbus' --docker-password=...`.
With `egressProxy.enabled`, add Harbor's address to `upgraderEgress`: the
upgrader checks the target's images there before an upgrade.

Nodes without internet also pull the cluster's own components (Argo CD,
Flux, Traefik) through the mirror: Argo CD's images are `imagePullPolicy:
Always`, so a restart (as after the sync timeout change in Install step 5)
fails with ImagePullBackOff unless quay.io is mirrored too. That is the
cluster administrator's mirror configuration, outside StatBus.

Our test boxes use Zot the same way (`ops/k8s/zot-up.sh`: on-demand sync of
`ghcr.io/statisticsnorway/**` under `ghcr/` and Docker Hub under
`dockerhub/`), with the node's own outbound HTTP(S) blocked
(`ops/k8s/zot-up.sh <flavour> firewall on`) to prove nothing pulls past it.

## Upgrade

The `statbus-upgrader` pod (values `upgrader.*`) is the site's host, as
a server is ([design](design/k8s-host-pod.md)). Its home volume
`upgrader-home` holds the checkout `~/statbus` and its `./sb`; it mounts
`db-data` (PostgreSQL's `pgdata/`) and `db-snapshots` (at
`~/statbus-upgrade-snapshots`, as on a server), uses ServiceAccount
`statbus-upgrader` and the site repository's deploy key from Secret
`statbus-site-deploy-key`. Its supervisor runs the upgrader's unit,
`./sb upgrade service`, as systemd does on a server. Start an upgrade
from the web UI, or with the same CLI as on a server, reached by
`kubectl exec` instead of ssh:

```sh
kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrade apply <full commit SHA or tag>'
kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb upgrader status'
```

The upgrade is the server's, step for step: the checkout moves to the
new commit (its signature verified), its `./sb` comes from
`statbus-sb:<commit>` and takes over, and the snapshot, migrations and
rollback are the same code. What differs is how a change of what runs
happens: every one is a commit to the site repository, applied by the
GitOps tool, of the values `running: {db, rest, app, worker, proxy}`
(false runs no pod) and, when the database starts at the new version,
`commitShort` with the checkout's chart. A preflight first checks that
every image of the version exists in the site's registry.

Progress is the server's marker, `~/statbus/tmp/upgrade-in-progress.json`
on the home volume. A restarted pod's supervisor starts the upgrader's
unit, which finishes a recorded upgrade or rollback, so the exec may end
early; `./sb upgrader logs` in the pod, or
`kubectl -n statbus logs deploy/statbus-upgrader`, shows the rest.

The pod's own image is its release's frame, named by digest
(`statbus-upgrader@<upgraderDigest>`, which `sb k8s seal` writes). An
upgrade's last finishing step names the new release's frame; when that
digest differs it is one more site commit, the GitOps tool replaces the
pod, and the new pod starts idle, as a server after a reboot. A release
whose frame did not change has the same digest and leaves the pod
running. A site's own registry mirror must keep the images' digests
(Harbor's proxy cache does; Zot from v2.1.22 with
`http.compat: ["docker2s2"]`).

## Recovery by hand

The upgrader's log names the step that failed. `./sb install` in the
pod's checkout repairs as on a server:
`kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb install'`.
Deleting the pod also makes the next one resume from the marker. The
snapshot is `pre-upgrade-active` on volume `db-snapshots`. Each change of
what runs is a commit, so Git history of the site repository is the
record of what ran when.

A database pod that never becomes ready (for example `ImagePullBackOff`
after a wrong `registry` value) blocks the fix: the database is a
StatefulSet, and its rolling update waits for the current pod to be
ready before it replaces it, so the corrected image is not applied.
After the GitOps tool shows the corrected revision, delete the pod
(`kubectl -n <namespace> delete pod db-0`); the StatefulSet recreates it
from the corrected template.
