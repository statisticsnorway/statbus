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
| db | StatefulSet `db` (PVCs `data`, `backup`) | PID 1 is `sb db supervise`; snapshot API on Service port 5480 |
| rest | Deployment `rest` | PostgREST image taken from `docker-compose.rest.yml` |
| app | Deployment `app` | |
| worker | Deployment `worker` | |
| proxy | Deployment `proxy`, Service `proxy` (80, 443, 5432) | Caddy holds the TLS certificate |
| (one-off) | Job `migrate-<version>` | `sb migrate up` from the db image |

Each workload's environment is exactly the environment Compose gives that
service, in Secret `statbus-env-<service>`. No configuration is typed into
the chart.

## Inputs a site provides

There is no `.env` on any host. A site keeps these, and only these:

| What | Where | Secret |
|---|---|---|
| `.env.config` (domain, slot code, mode, memory) | operator's checkout, input to `sb config generate` | no |
| `.env.credentials` (generated passwords, `JWT_SECRET`, `DB_SUPERVISOR_TOKEN`) | same | yes |
| `.users.yml` (first users) | same | yes |
| TLS certificate and key, when not using Let's Encrypt | `TLS_CERT_FILE`/`TLS_KEY_FILE` in `.env.config` | key yes |
| age key pair | public key in the site repository's `.sops.yaml`; private key with the operator (and in the cluster for Flux) | private yes |

`sb config generate` turns them into `.env` and `caddy/config/`; `sb k8s
seal` turns those into the site repository. Secrets in the site repository
are SOPS-encrypted; only the age private key opens them.

## Site repository

```
values-site.yaml          commitShort (the version) and the site's chart values
chart/                    helm/statbus of that version (sb k8s seal copies it)
objects/*.json            ConfigMaps (Caddy, postgres files, maintenance page)
objects/*.sops.json       Secrets, SOPS-encrypted for the age recipient
.sops.yaml                the age recipient
```

Chart values a site may set in `values-site.yaml` (defaults in
`helm/statbus/values.yaml`): `registry`, `imagePullSecrets`,
`imagePullPolicy`, `appArmorProfile`, `db.storage`, `db.storageClass`, `db.shmSize`,
`db.backupStorage`, `proxy.serviceType`, `proxy.dataStorage`.
`commitShort` and `postgrestImage` are written by `sb k8s seal`.

Node prerequisite: on nodes where containerd's AppArmor profile is stacked
with `unconfined` (seen on Ubuntu 26.04 with kernel 7.0), signals between
processes of one container are denied and PostgreSQL hangs at its first start.
Check with `journalctl -k | grep 'apparmor="DENIED" operation="signal"'`; if
it shows, set `appArmorProfile: Unconfined` in `values-site.yaml`.

Database memory: `sb config generate` sizes PostgreSQL from the machine it
runs on. Pin it for the cluster node in `.env.config`, with a comment, e.g.
`DB_MEM_LIMIT=4G # cluster node`.

## Install

1. Generate the configuration in a StatBus checkout of the version to run:

   ```sh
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

4. Point the GitOps tool at the site repository, path `chart`, values file
   `../values-site.yaml` (Argo CD `helm.valueFiles`, Flux HelmRelease
   `valuesFiles`). It deploys db, then the migrate Job runs the migrations,
   then the site answers.

5. Grant the upgrader (once, by the cluster administrator):
   `kubectl apply -f ops/k8s/upgrader-argocd-grant.yaml` or
   `ops/k8s/upgrader-flux-grant.yaml`.

## Namespace-only access

A site administrator with the `admin` role in one namespace can install and
run StatBus (verified on k3s). The cluster administrator grants three things
once: Traefik route objects in the namespace
([`ops/k8s/namespace-site-grants.yaml`](../ops/k8s/namespace-site-grants.yaml)),
the Traefik `postgres` entrypoint
([`ops/k8s/traefik-postgres-entrypoint.yaml`](../ops/k8s/traefik-postgres-entrypoint.yaml)),
and the upgrader's grant on the one GitOps object
([`ops/k8s/upgrader-argocd-grant.yaml`](../ops/k8s/upgrader-argocd-grant.yaml)
or [`upgrader-flux-grant.yaml`](../ops/k8s/upgrader-flux-grant.yaml)).
`sb k8s apply -n <namespace>` places the site's objects in that namespace.

## Upgrade

Run the target version's upgrader in the cluster: fill in
[`ops/k8s/upgrade-job.yaml`](../ops/k8s/upgrade-job.yaml) (version, site
repository URL, site URL) and `kubectl -n statbus apply -f` it. It runs
`sb k8s upgrade <version>` from the target's own db image, as
ServiceAccount `statbus-upgrader`, with `DB_SUPERVISOR_TOKEN` from Secret
`statbus-env-db` and the site repository's deploy key from Secret
`statbus-site-deploy-key`.

It checks every image exists (refuses otherwise, nothing changed), turns on
the maintenance page, snapshots the database, commits the new version to
the site repository, waits for it to be applied and migrated, and turns the
maintenance page off. If anything after the commit fails, it reverts the
commit, ends a stuck sync, replaces a db pod stuck on the failed version,
restores the snapshot and turns the maintenance page off.

## Recovery by hand

The upgrader's log names the step that failed. The snapshot is
`/var/lib/postgresql/backup/pre-upgrade-active` in the db pod;
`POST http://db:5480/restore` with the supervisor token restores it. Git
history of the site repository is the record of what ran when.
