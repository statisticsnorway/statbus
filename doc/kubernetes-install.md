# StatBus on Kubernetes

StatBus runs on Kubernetes from the Helm chart `helm/statbus`, deployed by a
GitOps tool (Argo CD or Flux) from a **site repository**. Docker Compose stays
the standalone runtime; both run the same images and the same generated
configuration (design: [doc/design/kubernetes-helm-argo.md](design/kubernetes-helm-argo.md)).

**Scope: a GitOps setup, Argo CD or Flux.** Every change an upgrade makes to
what runs is a commit to the site repository, which the GitOps tool applies
and reports applied, and the upgrader waits for that report. Installing the
chart by hand (`helm install`, `kubectl apply`) is therefore not supported:
such a site could start, but never upgrade or roll back.

Supported stacks: k3s with Flux, and k3s 1.37 with Argo CD 3.3 and Traefik.
Others on request.

To see it first on a throwaway cluster: [Trying StatBus on Kubernetes by
hand](kubernetes-try-it.md).

## What runs

| Compose service | Kubernetes object | Notes |
|---|---|---|
| db | StatefulSet `db` (PVC `db-data`) | PostgreSQL itself is the main process; the same image as Compose, its server files from the upgrader's checkout; follows the upgrader pod's node |
| (host) | Deployment `statbus-upgrader` (PVCs `upgrader-home`, `db-data`, `db-snapshots`, `db-backups`, `maintenance`) | the counterpart of a server's host ([design](design/k8s-host-pod.md)): the checkout `~/statbus` and its `./sb`, the upgrader's unit under a small supervisor. Never switched off; installs at its first start and runs each upgrade |
| rest | Deployment `rest` | PostgREST image taken from `docker-compose.rest.yml` |
| app | Deployment `app` | |
| worker | Deployment `worker` | |
| proxy | Deployment `proxy`, Service `proxy` (80, 443, 5432) (PVCs `proxy-data`, `maintenance` read-only) | Caddy holds the TLS certificate and serves the maintenance folder; follows the upgrader pod's node |

Every pod runs on Linux nodes (`nodeSelector: kubernetes.io/os: linux`).

Each workload's environment is exactly the environment Compose gives that
service, in Secret `statbus-env-<service>`. No configuration is typed into
the chart.

## Inputs a site provides

There is no `.env` on any host. A site keeps these, and only these:

| What | Where | Secret |
|---|---|---|
| `.env.config` (domain, slot code, mode, memory) | the upgrader pod's checkout `~/statbus`; at the first install, the operator's checkout | no |
| `.env.credentials` (generated passwords, `JWT_SECRET`) | same | yes |
| `.users.yml` (first users) | same | yes |
| TLS certificate and key, when not using Let's Encrypt | `TLS_CERT_FILE`/`TLS_KEY_FILE` in `.env.config` | key yes |
| age key pair | public key in the site repository's `.sops.yaml`; private key with the operator, never in the cluster | private yes |

The workstation's install (`./sb install --k8s`) takes, from its
environment:

| Variable | What | Secret |
|---|---|---|
| `STATBUS_SITE_REPO_URL` | the site repository's ssh URL, as the cluster reaches it | no |
| `STATBUS_SITE_PUSH_URL` | where this workstation pushes, when it reaches the Git host by another URL than the cluster does (default: `STATBUS_SITE_REPO_URL`) | no |
| `STATBUS_SITE_DEPLOY_KEY` | private key file with write access to the site repository | yes |
| `STATBUS_SITE_KNOWN_HOSTS` | known_hosts file with the Git host's key | no |
| `SOPS_AGE_KEY_FILE`, `SOPS_AGE_RECIPIENTS` | the age private key file and its public key | key yes |
| `STATBUS_K8S_NAMESPACE`, `STATBUS_K8S_SITE_REPO` | the site's namespace (default `statbus`) and the local copy of the site repository (default `<checkout>-repo`) | no |
| `STATBUS_REPOSITORY` | the site's Git mirror of the StatBus repository (see the cluster team's page) | no |
| `STATBUS_REGISTRY`, `STATBUS_DOCKERHUB_REGISTRY` | a registry mirror for StatBus's and Docker Hub's images (see Registry mirror) | no |
| `STATBUS_REGISTRY_USER`, `STATBUS_REGISTRY_PASSWORD` | the mirror's pull account | password yes |
| `STATBUS_REGISTRY_CA` | the mirror's CA certificate file, when a private authority issued its certificate | no |

The install writes what follows from them into `values-site.yaml` and the
namespace (pull secret, CA); a rerun with changed inputs rewrites them.

`sb config generate` turns them into `.env` and `caddy/config/`; `sb k8s
seal` turns those into the site repository. Secrets in the site repository
are SOPS-encrypted; only the age private key opens them.

The sealed Secrets are what the cluster starts with. From then on the
upgrader pod's checkout `~/statbus` is the one home of the site's settings,
as `~/statbus` is on a server: whenever the upgrader recreates a service (an
upgrade, a rollback, `./sb install` in the pod) it first writes, from the
checkout, that service's Secret `statbus-env-<service>` (as Compose
recreates a container from `.env`), Secret `statbus-project-files`,
ConfigMap `statbus-caddy-config` and Secret `statbus-custom-certs`, and
seals each one that changed into the site repository in the same commit,
encrypted for the public key in `.sops.yaml` (the private key never enters
the cluster). So a setting a new version adds reaches its pods in the same
upgrade, a new Caddyfile replaces the proxy, and the site repository always
holds the site's current settings.

### Changing a setting

Change it where a server's operator does, in the checkout, here the
upgrader pod's: edit `.env.config` there (the pod has no editor: `sed -i`,
or `kubectl cp` it out and back), or run `./sb upgrade trust-key add
<github-user>` or `./sb cert install` there, then `./sb config generate` and
`./sb install`. For example:

```sh
kubectl -n statbus exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus &&
  sed -i "s/^PUBLIC_DEBUG=.*/PUBLIC_DEBUG=true/" .env.config &&
  ./sb config generate && ./sb install'
```

`./sb install` recreates the services with the new settings and seals them
into the site repository; the next upgrade keeps them. A change made only in
a workstation's copy reaches nothing: `install.sh --k8s` run again on a live
site takes the site's files from the site repository (decrypting them with
`SOPS_AGE_KEY_FILE`), not from the workstation.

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
chart/                    helm/statbus of that version (the install copies it)
objects/*.json            ConfigMaps (Caddy, maintenance page); PostgreSQL's files are the checkout's, as in Compose
objects/*.sops.json       Secrets, SOPS-encrypted for the age recipient
.sops.yaml                the age recipient
```

Chart values a site may set in `values-site.yaml` (defaults and comments
in `helm/statbus/values.yaml`): `imagePullPolicy`, `appArmorProfile`,
`appArmorProfiles`, `db.memory`, `db.storage`, `db.storageClass`,
`db.shmSize`, `db.snapshotsStorage`, `db.backupsStorage`, `proxy.serviceType`, `proxy.dataStorage`,
`upgrader` (`version`, `homeStorage`, `maintenanceStorage`),
`traefikPassthrough` (Traefik in front, with `proxy.serviceType:
ClusterIP`), `egressProxy`. The install writes the rest: `commitShort`,
`postgrestImage` and `upgraderDigest` (which the upgrader moves on), and
from its inputs `registry`, `dockerHubRegistry`, `imagePullSecrets`,
`registryCA` and `upgrader` `repo`, `gitops`, `siteURL` and
`statbusRepository`.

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

Volumes and sizes in `values-site.yaml`: `db.storage` (`db-data`, default
`20Gi`), `db.snapshotsStorage` (`db-snapshots`, default `40Gi`, room for a
copy of the database), `db.backupsStorage` (`db-backups`, default `40Gi`,
room for the retained dumps, `BACKUP_RETENTION`), `upgrader.homeStorage`
(`upgrader-home`, default `5Gi`), `upgrader.maintenanceStorage`
(`maintenance`, default `1Gi`: what Caddy serves while the app is down)
and `proxy.dataStorage` (`proxy-data`, default `1Gi`).
Each is its own volume, so a full backup disk never stops an upgrade's
snapshot, given storage that enforces the sizes
([cluster team](kubernetes-cluster-admin.md#run-this-then-send-back-its-directory)).
The health reading (`/monitor`) judges each of the upgrader's volumes by
its own fill: above 80% a warning, above 90% critical, naming the volume.

Database memory: `db.memory` in `values-site.yaml` (default `8Gi`, the
minimum; `12Gi` recommended for production, as a 16 GB server gives the
database 12G). It is the db pod's memory request and limit, and PostgreSQL
sizes itself from the same number at start (`sb db memory-env`: shared_buffers
1/4, effective_cache_size 3/4, as on a server). Whole `Gi` or `Mi` only.
`DB_MEM_LIMIT` in `.env.config` has no effect on Kubernetes. Check:
`kubectl -n statbus get pod db-0 -o jsonpath='{.spec.containers[0].resources}'`
and `kubectl -n statbus exec db-0 -- psql -U postgres -Atc 'SHOW shared_buffers'`.

## Install

From a workstation with `kubectl` (its current context the site's cluster),
`sops`, `git` and `curl`, the same installer as on a server:

```sh
export STATBUS_SITE_REPO_URL=ssh://git@git.example.org/statbus-site.git
export STATBUS_SITE_DEPLOY_KEY=~/statbus-site/deploy_key
export STATBUS_SITE_KNOWN_HOSTS=~/statbus-site/known_hosts
export SOPS_AGE_KEY_FILE=~/age.key           # the age private key
export SOPS_AGE_RECIPIENTS=age1...           # its public key
# Only with a Git mirror of the StatBus repository (cluster team's page):
# export STATBUS_REPOSITORY=https://git.example.org/statbus.git
curl -fsSL https://statbus.org/install.sh | bash -s -- --k8s
```

The install takes the GitOps tool and Traefik's address from ConfigMap
`statbus-cluster`, which `sb k8s cluster-setup` writes in the site's
namespace; without it, the install stops and names that step. Where
Traefik's address is not recorded, it checks the site where public DNS
sends its name.

Without `--k8s` the installer asks server or Kubernetes. It fetches the
version's `./sb` and checkout into `~/statbus`, and `./sb install --k8s`
there does the rest, each step safe to run again:

1. The site's settings, as on a server: the same questions (or
   `STATBUS_ENV_CONFIG`), users file (`STATBUS_USERS_FILE`), trusted
   release signer (`--trust-github-user`) and certificate (`STATBUS_TLS_*`,
   for TLS behind Traefik without Let's Encrypt), then `sb config generate`.
2. The site repository (local copy `~/statbus-repo`, or
   `STATBUS_K8S_SITE_REPO`): the chart and the site's objects at this
   version, Secrets SOPS-encrypted, then commit and push.
3. The namespace (`STATBUS_K8S_NAMESPACE`, default `statbus`): the site's
   Secrets and ConfigMaps (decrypted on this machine, never written to disk
   in plaintext), the upgrader's deploy key, and with a registry mirror its
   pull secret and CA (see Registry mirror).
4. The cluster team's part (`sb k8s cluster-setup`, run by them first):
   the GitOps tool's objects, its repository credentials and the
   upgrader's grant are in place in the tool's namespace. A missing one
   stops the install, naming it. Where this account may not read that
   namespace, the send-back checklist stands for them. On Flux, where it
   may, the install asks the GitRepository to fetch the pushed commit.
5. The upgrader's grant from that setup lets it ask for a refresh after
   each push and end a stuck sync, on exactly the site's GitOps objects.
6. The GitOps tool deploys the `statbus-upgrader` pod and db. The pod's
   first start clones the site's version into `~/statbus` and runs `./sb
   install` there, as on a server: the database, users, services, then the
   upgrader. The upgrader pod then reports that version installed.
7. The site, reached as a visitor reaches it, through its own name
   (`SITE_DOMAIN`): public DNS must send the name to the address the
   cluster gave Caddy (the `proxy` Service's LoadBalancer address, or,
   with Traefik passing TLS through, Traefik's), and that address must
   answer HTTPS on 443 and PostgreSQL over TLS on 5432 (SNI, ALPN
   `postgresql`, as pgAdmin and DBeaver connect). Within 3 minutes it
   does, or the install fails naming the missing step: the name does not
   resolve publicly, it resolves elsewhere, or the address does not answer
   on 443 or on 5432. The certificate is verified for the name against
   this workstation's trusted authorities; a site certificate from a
   private authority needs `STATBUS_K8S_SITE_CA`, that authority's
   certificate file. The cluster's own resolver is the cluster team's and
   is not checked.

Run on a live site, the install installs the version the site runs (its
site repository's `commitShort`) and refuses another: upgrades go through
the upgrader (Upgrade below). It takes the site's settings from the site
repository, the sealed copy of the upgrader pod's checkout, and writes them
into the workstation's checkout before step 1, so step 1 finds them done
(Changing a setting above).

Argo CD global sync timeout: `controller.sync.timeout.seconds` in
ConfigMap `argocd-cmd-params-cm` (namespace argocd; the application
controller reads it as `ARGOCD_APPLICATION_CONTROLLER_SYNC_TIMEOUT`;
unset or `0` means none). It is not `timeout.reconciliation` in
`argocd-cm`, which is the repository poll interval. Without it, a sync
that waits on a resource that never becomes healthy runs until the
upgrader ends it, which needs the grant. The cluster team sets it
([what we need from the cluster team](kubernetes-cluster-admin.md#run-this-then-send-back-its-directory));
`sb k8s cluster-setup` asks for it, sets it and restarts the controller;
its `--check` fails while it is unset. It must exceed the longest migration.

## Namespace-only access

The cluster team's part is one page to hand them: [what we need from the cluster team](kubernetes-cluster-admin.md).

A site administrator with the `admin` role in one namespace can install and
run StatBus (verified on k3s, rehearsal 2026-12-03 with a ServiceAccount
kubeconfig). `sb k8s cluster-setup` makes that kubeconfig and does, with
the cluster team's rights, everything else outside the namespace: the
GitOps tool's objects, the Traefik `postgres` entrypoint, and the
upgrader's grant on the one GitOps object (source
[`cli/internal/k8s/grants/`](../cli/internal/k8s/grants/)); the GitOps
tool's controller creates the chart's objects, Traefik routes included.
The install places the site's Secrets and ConfigMaps in that namespace.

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
| upgrader | `api.github.com`, `github.com`, `codeload.github.com` | the StatBus repository: versions and tags (`git fetch`); none with a [Git mirror](kubernetes-cluster-admin.md#optional-a-git-mirror-of-the-statbus-repository), whose host is allowed instead (one inside the cluster goes in `upgraderEgress`) | egress proxy |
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

Then give the install the mirror (Inputs a site provides):

```sh
export STATBUS_REGISTRY=harbor.example.org/ghcr/statisticsnorway
export STATBUS_DOCKERHUB_REGISTRY=harbor.example.org/dockerhub
export STATBUS_REGISTRY_USER='robot$statbus' STATBUS_REGISTRY_PASSWORD=...
# export STATBUS_REGISTRY_CA=~/harbor-ca.crt   # a private authority's certificate
```

It writes `registry`, `dockerHubRegistry` and `imagePullSecrets` (and
`registryCA`) into `values-site.yaml` and creates the pull secret
`statbus-registry` (and ConfigMap `statbus-registry-ca`) in the namespace.
With `egressProxy.enabled`, add Harbor's address to `upgraderEgress`: the
upgrader checks the target's images there before an upgrade.

Nodes without internet also pull the cluster's own components (Argo CD,
Flux, Traefik) through the mirror: Argo CD's images are `imagePullPolicy:
Always`, so a restart (as after setting the Argo CD sync timeout)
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
`db-data` (PostgreSQL's `pgdata/`), `db-snapshots` (pre-upgrade
snapshots, at `~/statbus-upgrade-snapshots`), `db-backups` (scheduled
`pg_dump` backups, at `~/statbus/dbdumps`) and `maintenance` (at
`~/statbus/maintenance`: the maintenance marker, live upgrade log, logs
and the `/monitor` health reading, which Caddy serves from the same
volume), each where a server keeps them, uses ServiceAccount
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
(`statbus-upgrader@<upgraderDigest>`, which the install writes). An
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
