# StatBus on Kubernetes with Helm and Argo CD: design question sheet

Ticket: hug task `3rpv14`. Status: open questions, prepared for owner review. Nothing here is decided.

**Pod model superseded (2026-12-04):** the upgrader pod as the db image of the site's version, its handover commit, `upgraderVersion` and the version content in the db image are replaced by the host-pod model in [k8s-host-pod.md](k8s-host-pod.md): a `statbus-upgrader` frame image with a supervisor, the checkout on a home volume, `sb` from `statbus-sb:<commit>`, and master's db image. The rest of this sheet is kept as the record of how the branch got there.

Target: Ubuntu LTS, a Kubernetes distribution, open source Argo CD, and an official StatBus Helm chart. The operator points an Argo `Application` at the chart, supplies site values, and gets a working StatBus.

## Current state (2026-12-19, read this first)

Branch `feat/k8s-prototype`, rebased on master aee15c75f, not on master. This section and the two after it (the agreed rows and the strategy) are current; every section after "Strategy" is the history of how we got here and describes earlier designs (the db supervisor, the migrate Job, `sb k8s upgrade`), all since removed.

**Principle (owner, 2026-12-02):** Kubernetes should be as little different from a server as possible. What `sb` does on a server's host, it does in the `statbus-upgrader` pod, with the same files and commands ([host pod design](k8s-host-pod.md), owner 2026-12-04).

**How a site runs**

| Server (Compose) | Kubernetes (chart `helm/statbus`) |
|---|---|
| Ubuntu host with systemd | the `statbus-upgrader` pod: a small image whose supervisor is PID 1, standing in for systemd |
| `~/statbus`, a checkout of the site's version, `./sb` from `statbus-sb:<commit>` | the same, on the pod's home volume |
| `statbus-upgrader@statbus.service` runs `./sb upgrade service` | the pod's supervisor runs the same command |
| Install: `install.sh --server`, which runs `./sb install` | `install.sh --k8s` on a workstation with kubectl: the same settings steps, then seals them into the site repository, places the Secrets in the namespace, checks the GitOps objects and the upgrader's grant, and it waits until the pod reports the version installed; in the pod, `./sb install` as on a server |
| PostgreSQL is the db container's main process, stopped by SIGINT | the same (db StatefulSet) |
| Docker Compose applies what runs | a commit to the site repository (`running.<service>`, `commitShort` with the version's chart), applied by Argo CD or Flux |
| Snapshot: db stopped, files copied to `~/statbus-upgrade-snapshots` | the same: a commit stops the db pod, the upgrader pod copies `db-data` to `db-snapshots` |
| Maintenance: the file `~/statbus-maintenance/active` | key `active` in ConfigMap `statbus-maintenance`, mounted where the same Caddyfile looks |
| Settings: `sb config generate` writes `.env` and the Caddy files | the same files, as Secrets (SOPS-encrypted in the site repository) and ConfigMaps |
| Operator access: ssh | `kubectl exec deploy/statbus-upgrader` |

An upgrade starts from the web UI or `./sb upgrade apply`, and runs the server's code step for step ([install guide, Upgrade](../kubernetes-install.md#upgrade)).

**Proven at d64731fce (2026-12-19), with the server ladder green at the same commit (smoke, LXD fleet 31 of 31, arcs):** the Kubernetes gates, 10 scenarios on each stack, 20 of 20 ([test/k8s](../../test/k8s/README.md)): missing images, unsigned target, normal upgrade (with and without a new upgrader frame), upgrader pod killed after its commit, upgrade service killed during the binary swap, failed migration with data restored, upgrader pod killed during the rollback, `./sb install` finishing an interrupted rollback, `./sb install` repairing a drifted role password. Earlier, on the same design: air-gap level 1 with every image through a registry mirror, 6 of 6 on each stack, and an upgrade scheduled from the web UI by a namespace-only administrator (2026-12-17); `install.sh --k8s` from a workstation, fresh, rerun and half-installed (2026-12-18).

**Still different from a server, and why**
- **Applying what runs:** a Git commit instead of `docker compose up`. GitOps owns the cluster, so this difference is inherent.
- **Cluster wiring:** the GitOps tool's objects, the upgrader's grant, Argo CD's sync timeout, the Kube API address, the AppArmor check and a registry mirror belong to the cluster team ([what we need from the cluster team](../kubernetes-cluster-admin.md)). A server has no such second party.
- **The upgrader pod's own image** is named by digest and replaced only when a release changes it; a server's systemd is never replaced by StatBus.

**Open** (from the rows below): L7 non-root pods; and for the owner, confirming the rows marked revised (L12, L13). Outside the rows: on a multi-node cluster the upgrader pod must mount the db's volumes, which holds for local disks and ReadWriteOnce volumes on the db's node, but a `ReadWriteOncePod` storage class refuses it; the partner's storage class decides this.

## Agreed in discussion (provisional, being confirmed one by one)

Directions agreed while working through the questions. The strategy is decided (S-A, see below). The status column (2026-12-20) says, for each row, whether it is built as agreed (with its evidence), revised by later work (to confirm), or open.

| # | Decision | Agreed | Status (2026-12-20) |
|---|---|---|---|
| L1 | Argo CD is the primary GitOps target; Flux and plain Helm must also work with the same chart. Development starts on the `ops/k8s-box.sh argo` box (k3s on Ubuntu 26.04). | 2026-12-01 | **Decided (owner, 2026-12-19): Argo CD and Flux only.** Kubernetes is supported as a GitOps setup: every runtime change of an upgrade is a commit the tool applies (L3), so a site installed by hand with `helm install` could never upgrade. The chart is the format both tools render; there is no plain-Helm install. Gates 20 of 20 on the two. |
| L2 | Secrets: SOPS + age in the site repo, decrypted by an in-cluster operator into ordinary Secrets; the chart only takes an `existingSecret` name, so it stays independent of Argo, Flux and Helm. The age private key is backed up outside the cluster. | 2026-12-01 | **Decided (owner, 2026-12-19): SOPS + age, decrypted by StatBus, never by the GitOps tool; the private key never in the cluster.** Same on Argo CD and Flux: the tool deploys only the chart. The install decrypts on the operator's workstation and applies the Secrets. The upgrader needs no key: like a server host it holds the site's files in its checkout (seeded once from Secret `statbus-project-files`) and at an upgrade writes the services' `statbus-env-<service>` Secrets through the Kube API (9ffe6m); encrypting needs only the public key in `.sops.yaml`. **One home (owner, 2026-12-19, skjn5m): done.** The upgrader pod's checkout `~/statbus` is the one home of the site's settings, as on a server: each recreating start (an upgrade, a rollback, `./sb install` in the pod) writes `statbus-env-<service>`, `statbus-project-files`, `statbus-caddy-config` and `statbus-custom-certs` from it and reseals each that changed into the site repository with the public key, in the same commit; a live site's `install.sh --k8s` takes the site's files from the site repository. Gates happy-upgrade (new Caddyfile served, setting sealed), workstation-rerun and pod-setting-survives-upgrade pass on Argo CD and Flux at b9b98cc3, with the full gate set. |
| L3 | Upgrades write to Git: the requirement is a Git repository plus an SSH deploy key with write access, no provider API. Install and every upgrade verify it by pushing and waiting until Argo/Flux reports that commit synced and healthy. | 2026-12-01 | **Built.** Since 2026-12-02 (owner) every runtime state change is a commit; the site repository is the operator's (D4). All gates. |
| L4 | Caddy stays the front door, with its own TLS (provided certificate or ACME) and the PostgreSQL TLS+SNI route on 5432 that pgAdmin and DBeaver use. The chart runs the same generated Caddy configuration as standalone; it does not move routing or TLS into a platform ingress. | 2026-12-01 | **Built and gated (d48tfk).** HTTPS through Caddy is asserted by every gate and by `site-up.sh`'s admin login. `install.sh --k8s` ends by connecting to PostgreSQL over TLS on 5432 through the site's name (SNI, ALPN `postgresql`, a startup message answered by PostgreSQL) on every gate site; gate unreachable-5432 blocks 5432 and sees the install name it. All gates pass on Argo CD and Flux at 35576530. |
| L5 | Storage: one database volume, one snapshot volume and one backup volume, at a server's paths. The snapshot volume holds the rsync snapshot folder (fast pre-upgrade copy with the database stopped); the backup volume holds the `pg_dump` folder, so a full backup disk never stops an upgrade's snapshot (owner 2026-12-20). | 2026-12-01, 2026-12-20 | **Built.** Volumes `db-data`, `db-snapshots` (`~/statbus-upgrade-snapshots`) and `db-backups` (`~/statbus/dbdumps`). happy-upgrade asserts the snapshot and a scheduled `pg_dump` younger than 24 hours on `db-backups`, none on `db-snapshots`. Owner decision 2026-12-20: containment holds only on storage that enforces each volume's size (k3s `local-path` does not). The cluster checklist states: the default storage class gives ReadWriteOnce volumes that pods on the same node can share, and enforces each volume's size; `sb k8s cluster-setup` checks it and records it in the send-back checklist (hug task ydsefs). The health reading's disk check judges each volume by its own fill, warning above 80% and critical above 90%, naming it (p9j6fy; on a box, `db-backups` filled to 96% read critical by name, 2026-12-20). |
| L6 | DNS: `sb` checks what it can see (public resolution through public resolvers, resolution and reachability from inside the cluster) and reports anything it cannot see as "not verifiable from here", never as a failure. Rerunning the command repeats the checks. | 2026-12-01 | **Decided (owner, 2026-12-20): folded into L10's address check; no in-cluster DNS check.** `install.sh --k8s` ends by reaching the site through its own name (HTTPS and 5432) and names the missing step: the name does not resolve publicly, it resolves elsewhere than the address the cluster gave Caddy, or that address does not answer on 443 or 5432. As on a server, the cluster's own resolver is the cluster team's; StatBus's pods use Kubernetes service names, and Caddy's certificate needs only the public name. The installer's public DNS check when asking for the domain stays (`install_domain.go`). **Built (d48tfk)**, see L10. |
| L7 | Non-root / restricted pods are deferred to a separate branch and agent, because they change the images and the Compose setup too. | 2026-12-01 | **Decided (owner, 2026-12-20): not built unless a site asks.** No site has; the partner's namespace enforces no Pod Security level. Kept as hug task jrz33w (one change for both runtimes, through master). Today only the egress proxy declares non-root; Caddy runs as root, and the db starts as root and switches to `postgres`. |
| L8 | **Database supervisor.** The database container's main process is `sb db supervise` (the existing `sb`, already in the `statbus-db` image), which starts PostgreSQL and keeps it running. It takes authenticated commands on an internal port: `snapshot` (stop PostgreSQL, rsync the data directory into the backup volume, start it again), `restore` (stop, rsync back, start) and `status`. PostgreSQL can thus stop and start while the container keeps running, so Kubernetes sees no change: no Git commit, no Argo/Flux drift, readiness reports not-ready during the copy. The same supervisor runs in the Compose `db` container, replacing today's separate alpine rsync container, so standalone and Kubernetes share one backup/restore path. It passes shutdown signals on (SIGINT fast shutdown, as Compose sets today) and never leaves PostgreSQL unsupervised. Two backup kinds, each for its purpose: **rsync** for the fast pre-upgrade snapshot and rollback; **`pg_dump`** for long-lived external backups and for downloading a dataset (migration elsewhere, sharing). Lands on the standalone path first as its own ticket, which this work depends on. | 2026-12-01 | **Decided (owner, 2026-12-19): no supervisor.** PostgreSQL is the db container's main process on both runtimes, stopped by SIGINT (fast shutdown); removed in 9d74e514e. A snapshot stops the db as a server does (on Kubernetes a `running.db: false` commit), the upgrader copies the files, and the db starts again; the commit-per-step upgrade (owner 2026-12-02) made this possible. The two backup kinds stay as agreed: rsync for the pre-upgrade snapshot and rollback, `pg_dump` for long-lived backups. |
| L9 | **Registry is site infrastructure, not ours.** By default the chart pulls our published images from ghcr.io (and PostgREST from Docker Hub), the same images the Compose release lists. A site that mirrors images sets the chart's single registry address and a pull secret; how it copies images (Harbor replication, `crane`, `skopeo`) is its own business, so `sb` gets no mirror command. Our test harness proves the override once with the reference registry (CNCF Distribution, `registry:2`, login enabled) on the dev box; Harbor needs no separate test because Kubernetes only uses its plain OCI pull. The release publishes the image list a site needs. | 2026-12-01 | **Built.** `registry`, `dockerHubRegistry`, `imagePullSecrets`, `registryCA`; air-gap level 1 through a Zot mirror, 6 of 6 on each stack (2026-12-17). **Decided (owner, 2026-12-20): level 1 is the target, plus an optional Git mirror of our repository.** Images reach the cluster only through the site's mirror, which pulls each image once per version, so neither ghcr.io nor Docker Hub's anonymous limit applies to nodes. Two things still reach github.com today: the upgrader's anonymous `git fetch` (tags every `UPGRADE_CHECK_INTERVAL`, the target commit per upgrade), which GitHub may refuse during its traffic protections, and, for a tagged release, its `release-manifest.json` and `./sb` from GitHub Releases (found 2026-12-20; the level-1 gates passed because the egress proxy allows GitHub). A site that wants none sets `upgrader.statbusRepository` to its own mirror (GitLab pull mirroring), and signed targets keep a mirror from slipping in code; on Kubernetes a release's `./sb` then comes from its `statbus-sb` image, as first start and commit upgrades already do, so the manifest is not needed there. Gate with Soft Serve's mirror and github.com blocked: hug task cdmzy6. **Built (cdmzy6):** on Kubernetes a tagged release's `./sb` comes from `statbus-sb:<commit>` and no GitHub Release is read; `upgrader.statbusRepository` (`STATBUS_REPOSITORY` at install) names the mirror, and the egress allowlist follows its host. Gate `test/k8s/gate-mirror.sh` passed on Argo CD and Flux at cce5bd545 (2026-12-21). Level 2 (no Git at all) waits until a site that runs a registry but no Git host asks; then a `statbus-git` image holding a git clone replaces github.com as the fetch source (owner, 2026-12-21; [registry-only release](registry-only-release.md)). |
| L11 | **Parity principle: Compose and Kubernetes run the same topology.** One Compose service is one Kubernetes workload with one container, same image, same command, same configuration files; no sidecars or multi-container pods that Compose cannot mirror. Where the two must differ, the difference is named in this sheet and tested, never implied. Every option the chart offers must justify the test cells it adds. | 2026-12-01 | **Built.** Each service's environment equals Compose's (`sb k8s render` test). The named differences: the `statbus-upgrader` pod stands for the server host, and the optional egress proxy. |
| L12 | **Caddy asks, nothing shared on disk (K-C).** Maintenance state and upgrade progress reach Caddy over HTTP from the upgrader, not through a shared folder, on both Compose and Kubernetes. | 2026-12-01 | **Decided (owner, 2026-12-20): one shared folder, as on a server.** Everything Caddy serves while the app is down (maintenance marker, live upgrade log, `logs/`, the `/monitor` health reading) moves on the server into one folder, `~/statbus/maintenance/` (hug task 404pxw, master). Kubernetes then mirrors it: one volume, written by the upgrader and read by Caddy, both on the db node; the ConfigMap marker built on 2026-12-02 is removed. **Built (5amxt1):** volume `maintenance`, read-write in the upgrader at `~/statbus/maintenance`, read-only in Caddy; the ConfigMap marker is gone. On the manual box (2026-12-20) an upgrade served the maintenance page with the live log and `/monitor` answered throughout; the health reading's services, API and site are measured through the cluster (qm20wj). The full gate set passed on Argo CD and Flux at cce5bd545 (2026-12-21). |
| L13 | **The upgrader tells Caddy once (M3).** When maintenance starts, the upgrader pushes the maintenance configuration to Caddy through Caddy's admin API, and pushes the normal configuration when it ends: two calls per upgrade, no per-request check, no polling. The admin API listens only on the internal network, never on a published port. If Caddy restarts during an upgrade it starts in normal mode, so the upgrader re-pushes when it sees the restart. Same on Compose and Kubernetes. | 2026-12-01 | **Replaced (owner, 2026-12-20):** no admin API, on either platform; Caddy reads the shared folder (L12), so a Caddy restart needs no re-push. |
| L10 | **Caddy is a `LoadBalancer` Service** for 80, 443 and 5432, one replica. Something in the cluster provides the address: the cloud, k3s ServiceLB, or MetalLB/kube-vip on bare metal; `sb k8s install` checks that the Service got an address and answers on all three ports, and names the missing piece when it stays pending. On k3s our boxes run without Traefik so ServiceLB gives Caddy 80/443. One Caddy replica because it shares state with the upgrader (maintenance marker, progress log); see "Open: where the upgrader runs". | 2026-12-01 | **Decided (owner, 2026-12-19): two front-door forms; the install verifies the site.** What owns 80/443 is the cluster's choice, independent of the GitOps tool: with nothing there, Caddy's Service is a `LoadBalancer` (minimal stack, flux box, k3s ServiceLB); with an ingress controller there, it passes TLS through to Caddy, whose Service is a `ClusterIP` (partner stack, argo box: Traefik, `traefikPassthrough`). Either way Caddy keeps the certificate and the 5432 route, the same configuration as a server. Traefik is the passthrough supported today; other ingress controllers on request. **Built (d48tfk):** `install.sh --k8s` ends by reaching the site through its own name at the address the cluster gave Caddy (the `proxy` LoadBalancer's, or Traefik's for passthrough), on HTTPS and PostgreSQL over TLS on 5432, and names the missing step: no address from the cluster, no public resolution, resolves elsewhere, no answer on 443 or 5432. Passes on both forms at 35576530 (flux LoadBalancer, argo Traefik passthrough); gate unreachable-5432 sees 5432 named. |

## Strategy (decided, owner 2026-12-01)

**S-A, both runtimes, with a narrow Kubernetes scope.**

- **Docker Compose stays the standalone runtime**, unchanged in spirit: one server, simple, hard to get wrong. Every installation is not moved to k3s; the operational load of a cluster (the "wall of diagrams" to find why a service does not run) is exactly what standalone sites must not carry.
- **The architecture is made compatible with Kubernetes in every case**, through shared principles rather than a second design: the parity principle (L11), the database supervisor (L8), Caddy asking over HTTP (L12), and coordination between upgrader, database and proxy that is event-driven, never polling and never adding traffic. That coordination design is not finished yet.
- **Exactly two Kubernetes stacks are supported and tested:**
  1. **Minimal stack**: k3s on Ubuntu with Flux (decided 2026-12-01). Same upgrade path as the partner stack (Git, L3), but a different tool, so the design never locks into Argo CD unknowingly: any place the two tools force different code is a named lock-in point, recorded in this sheet when found. Box: `ops/k8s-box.sh flux`.
  2. **The partner stack**: k3s 1.37 with Argo CD 3.3 (installed by Helm), Traefik as the ingress, namespace-only access, the site's own GitLab and image registry, amd64 (see 9h). Box: `ops/k8s-box.sh argo`, which already runs k3s 1.37; it needs Traefik back on for the TLS passthrough test (option A, 9i).
- **Any other stack only on request.** Because the design reuses the same chart, images and `sb` code, adding a stack when a site asks should be small work; we do not pre-emptively support or test the platform matrix (9g is background, not commitments).
- **Testing stays split by runtime.** The existing LXD release ladder remains Docker Compose focused and unchanged. Each Kubernetes stack gets its own machine and test run, running concurrently with the LXD ladder, not folded into it.
- **Our own instances (owner, 2026-12-19):** niue stays Docker Compose only. A Kubernetes instance of our own, on a server of its own as the Kubernetes canary, is for the owner to take up with the team.

### Former options (kept for the record)

Should StatBus keep Docker Compose as the standalone runtime and add Kubernetes as a second supported runtime, or move every installation to k3s (single-node Kubernetes on the same Ubuntu server) with an upgrade path from Compose, so there is one runtime?

- **S-A. Both runtimes.** Compose stays as today; Kubernetes added for sites that have a cluster. Cost: two runtimes to build, test and support, held together by the parity principle (L11).
- **S-B. k3s everywhere.** A standalone server becomes a one-node k3s cluster running the same chart; Compose is retired after a migration path. Cost: every installation gets Kubernetes' moving parts (k3s itself, containerd, the API server, its upgrades and certificates), and an existing-install migration to build and prove.
- **S-C. Compose only.** Kubernetes sites run our Compose stack on a VM they provide. Cost: does not meet partners who require their cluster.

Decided: S-A (above). S-B and S-C are not pursued.

## Built and run, night of 2026-12-01/02 (branch feat/k8s-prototype)

**Superseded (2026-12-20).** This section records the prototype of that night. Its commands and the migrate Job have since been removed: `sb k8s` holds only `cluster-setup`; `install.sh --k8s` runs `./sb install`, which renders the site's settings and seals them into the site repository (L2); the upgrader pod runs `./sb upgrade service` and migrates as a server does (Current state above). The rows below keep what was true then.

**Morning summary.** Branch `feat/k8s-prototype` is rebased on master. Its 59 commits (none reach master) take a site from nothing to serving, upgrade it, and recover it, on both supported stacks, with one CLI (`sb k8s render|seal|apply|upgrade`), one chart, and the same images and generated configuration as Compose. The Kubernetes gate scenarios in [test/k8s](../../test/k8s/README.md) pass on k3s+Flux and k3s+Traefik+Argo CD: happy upgrade, missing images, upgrader killed after its commit, failed migration with data restored, upgrader killed during its rollback. Compose keeps working: Go suite green, fast SQL suite 150/150 on the new db image, a volume made by master's db image opens under the new image with data intact, and the standalone install-recovery scenarios `5-install-seed-on-populated` (release v2026.12.0, then the branch over populated data) and `3-postswap-worker-ddl-deadlock` pass on fresh VMs, after fixing N8. A provided TLS certificate is served by the real proxy image from the path the chart mounts.

Ready to merge after review (changes Compose too, so it needs the release gates):
- db image: `setpriv`, no baked credentials, carries `sb`, migrations, dbseed and the chart; `sb db supervise` as PID 1 (Compose and Kubernetes).
- `start-postgres.sh` runs a given command instead of a second server (`docker compose run --rm db sb ...`).
- `dbroute`: container-network endpoint from `STATBUS_DB_HOST/PORT`.
- Compose gets a `<instance>-db-backup` volume (the supervisor's hold file and snapshots).

Kubernetes-only, additive (no effect on Compose sites): `cli/internal/k8s`, `cli/cmd/k8s.go`, `helm/statbus`, `ops/k8s/*`, `test/k8s`, the install guide.

Open for the owner (one question each, asked on the tickets): D4 repository location (built against a URL, tested with in-cluster Soft Serve); D5 the GitOps grant as an admin-applied manifest (as built); D6 the upgrade order (as built, section below); whether the standalone upgrader also uses the supervisor's hold instead of stopping the container (a968t2; the copy is already the same); N2 below.

The prototype's stand-ins are replaced by product code, and each piece ran on the Argo box from a clean namespace. The findings tables further down are kept as they were; this section says what changed.

| Piece | What it is now | Evidence |
|---|---|---|
| db image | `setpriv` instead of setuid `gosu`; no baked database names or passwords (F-b gone); carries `sb`, `migrations/`, `dbseed/` under `/statbus` (D1: no separate migrate image); `rsync` and `openssh-client` for the supervisor and the upgrader | local probe: postgres runs as postgres without gosu; CI green |
| Migrations | `docker compose run --rm db sb migrate up` on Compose, the migrate Job on Kubernetes, same image, same command. `STATBUS_DB_HOST/PORT` from the runtime tell `sb` the container-network address (F-c) | Compose: 500 migrations on a fresh volume in 54 s; cluster: migrate Job 500 applied |
| Configuration (D3) | `sb k8s render` loads the Compose project with the Compose loader and writes each service's environment as Secret `statbus-env-<service>`, plus ConfigMaps. A test compares it with `docker compose config` | parity test passes; byte-equal to the earlier shell render. Now: `./sb install` renders, `sb k8s render` removed (skjn5m) |
| Secrets (L2) | `sb k8s seal` writes the site repository (chart, `values-site.yaml`, Secrets SOPS-encrypted for an age recipient); `sb k8s apply` decrypts with the operator's age key and applies. No in-cluster operator | 6 sealed Secrets, applied, site healthy. Now: `./sb install` seals and applies, and the upgrader reseals from its checkout (L2); `sb k8s seal` and `apply` removed (skjn5m) |
| Supervisor (L8, task a968t2) | `sb db supervise` is PID 1 of the db container on both runtimes: PostgreSQL is its child, SIGINT/SIGTERM become a fast shutdown. Revised 2026-12-02 (owner): no API, no token. The upgrader writes `hold` on the shared backup volume, the supervisor stops PostgreSQL and answers `held`, the upgrader copies the files itself and removes `hold`. A db container that starts while `hold` is set stays stopped | unit tests: hold, snapshot, restore, release with fast shutdown each time; hold at start keeps PostgreSQL stopped |
| Maintenance (L12/L13 revised; 5amxt1) | the server's maintenance folder as its own volume `maintenance`: the upgrader writes the marker `active`, the live upgrade log, the upgrade logs and the health reading in the checkout's `maintenance/`; the proxy mounts it read-only at `/statbus-maintenance`, on the upgrader's node. The same Caddyfile as Compose, no admin API on the pod network; survives a Caddy restart | 503 within 10 s, normal within 48 s (ConfigMap marker, before 5amxt1) |
| Upgrader (D5, D6) | Revised 2026-12-02 (owner): Deployment `upgrader`, a long-running pod of the site's db image on the db's node with the db's volumes (pod affinity; proven: a second pod mounts the RWO volumes and survives a db pod delete), the Kubernetes counterpart of the server host. `kubectl exec deploy/upgrader -- sb k8s upgrade <version>`; progress in `k8s-upgrade.json` on the backup volume, and each upgrader pod resumes it at start, since the commit replaces the pod. The target's chart is fetched from the StatBus repository at the target commit. Before: `sb k8s upgrade <version>`, a Job of the target's db image: image and chart preflight, maintenance on, snapshot, one commit with version and chart (rebase and retry), wait applied and migrated, maintenance off; on failure revert that commit, end a stuck sync, replace an unready db pod, restore the snapshot. Re-running it finishes an interrupted upgrade or rollback | upgrade 7f7ff1f3 -> 1838df2e: 3 min 50 s, maintenance page for 2 min 43 s, no other errors, probe row kept, login after; a version without images refused at preflight, site untouched; gates in test/k8s (results there) |
| Chart | every default in the templates (Flux values replace, lock-in 1), `imagePullSecrets`, backup volume, PostgREST image taken from Compose, upgrader ServiceAccount and namespace Role; the grant on the GitOps object is an admin manifest in `ops/k8s/` | `helm lint`; both installs |
| Install guide | [doc/kubernetes-install.md](../kubernetes-install.md): inputs a site keeps (no host `.env`), site repository layout, install and upgrade steps | |

New findings:

| # | Found | Fix |
|---|---|---|
| N1 | On Ubuntu 26.04 (kernel 7.0) with k3s, every container process runs under a stacked AppArmor label (containerd's profile stacked with `unconfined`) that **denies signals between processes of the same container**. PostgreSQL wakes backends with SIGURG, so the first start hangs in its init; Caddy and PostgREST log the same denials but tolerate them. The gosu hang (F-a) was one symptom. Same image: default profile hangs, `Unconfined` initializes. | Host issue, fixed in containerd 2.3.8 and 2.4.3 (k3s v1.37.4+k3s1, a stable release). **Decided (owner, 2026-12-22): every pod runs under `RuntimeDefault`;** a node with an older containerd updates it, and `sb k8s cluster-setup --check` names the fault (ka1h9v). |
| N2 | A stop before `init-db.sh` runs (here the hang of N1) leaves a cluster that the next start reports healthy ("Skipping initialization") with no roles: the boundary `start-postgres.sh` documents as not covered, assuming such a stop fails loudly. On Kubernetes it did not. | Open: a sentinel that spans the whole first initialization. Recovery: delete the data volume. |
| N3 | `sb config generate` sizes database memory from the operator's machine, not the cluster node (F-d still open). | Operator pins `DB_MEM_LIMIT` (with a comment); proper fix: size from chart values. |
| N4 | On Argo CD the migrate Job is a Sync hook: a failing migration keeps the sync Running, so an upgrader waiting for "applied" never sees the failure. | Upgrader watches the Job from the commit on; the Job fails once (`backoffLimit: 0`). |
| N5 | Found by running the gates: Flux writes the release revision as `<chart version>+<12 hex>.<n>`; a Job has no git identity for the rollback's commit; a re-run upgrader treated a half-done rollback as a new upgrade and asked for a new snapshot. | Fixed, each with a test that fails without the fix. |
| N6 | The first failed-migration evidence was void: the fixture's `UPDATE` had no `WHERE`, `pg_safeupdate` refused it, so no data changed before the failure. | Fixture fixed; the gate now asserts the migration reached its deliberate failure. |
| N8 | Found by the standalone install-recovery scenario `5-install-seed-on-populated` on a real VM: a site installed with an earlier release has no `DB_SUPERVISOR_TOKEN` in its `.env`; the compose file required it, so installing the branch over it refused (exit 78). | Token made optional; then that scenario and `3-postswap-worker-ddl-deadlock` pass on fresh VMs. Since the 2026-12-02 revision there is no token at all. |
| N7 | A namespace `admin` can install and run the site; the cluster administrator grants three things: Traefik route objects in the namespace, Traefik's `postgres` entrypoint, and the upgrader's get/patch on the one GitOps object. | `ops/k8s/namespace-site-grants.yaml` (removed 2026-12-19: under a GitOps tool its controller creates the routes, L1) and the two grant files; install guide. |

## Prototype findings (2026-12-01, branch feat/k8s-prototype)

Built and run, not reasoned. Branch `feat/k8s-prototype` (never merged to master) holds the chart `helm/statbus/`, the installer `ops/k8s-install.sh`, `postgres/Dockerfile.migrate`, and a branch-only CI trigger so each push publishes images. Boxes: `statbus-k8s-argo` (k3s + Argo CD, fsn1) and `statbus-k8s-flux` (k3s + Flux, hel1), both from `ops/k8s-box.sh`.

**Verdict: feasible for install and upgrade.** Every step from install to a Git-driven upgrade ran on both stacks. Nothing found needs a different architecture; the gaps are small, named, and mostly in images and `sb`. The verdict does not yet cover the items under "Not yet exercised" below.

### Not yet exercised (still speculation)

- Rollback after a failed migration or failed health check: not run. A failed image pull was run (F-i) and recovered only with manual steps; snapshot restore through a supervisor (L8) was only probed with a shell stand-in, not `sb`.
- Backup volume and `pg_dump` folder (L5): not in the chart yet.
- Secrets through SOPS + age (L2) for the real StatBus credentials: a probe Secret was decrypted on both stacks (O13), but the chart still reads plain Secrets made by the installer.
- Registry override with a pull secret (L9): pods pulled from an authenticated mirror with a pull secret (O14), but the negative test (no secret must fail) was inconclusive on a node that already held the layers; the chart does not yet set `imagePullSecrets`.
- DNS check (L6) and `/monitor` behind the cluster Caddy.
- Maintenance page and read-only window during a real upgrade (F-f): users saw an outage instead.
- The partner stack's Traefik in front of Caddy (TLS passthrough, 9i), namespace-only access, and Ceph-backed storage.
- The gosu fix (F-a) in the image itself; only the AppArmor workaround ran.
- Plain `helm install` was used on the Argo box before handing over to Argo; `sb k8s install` does not exist yet.

### Requirement to evidence map

| Requirement (ticket 3rpv14 and the agreed rows) | Check run | Observed result |
|---|---|---|
| Acceptance 1: fresh Ubuntu LTS + Kubernetes + Argo reaches a working login from a chart and site values | Argo box: chart from site repo, login via public URL | met on k3s (O5, O6); not on a released chart (prototype branch) nor on the partner's distribution |
| Acceptance 3: a version bump through Argo upgrades including migrations, in a real cluster | Git commit 105b60eb -> 5d4edfde; in-cluster upgrader to e48c11f0 | met (O7, O9); failure path needs manual recovery (F-i) |
| Acceptance 8: values/Secret keys documented, no host .env | none | not met: the prototype derives Secrets from a generated `.env` (D3) |
| Acceptance 9: field-report items fixed | A2 reproduced and worked around (F-b); items 9 and 10 did not recur (O8; `PGRST_APP_SETTINGS_REFRESH_JWT_EXP` in the cluster Secret is the string `2592000`, copied from Compose, and a successful login runs the `::int` cast) | partly |
| L2 SOPS+age, tool-neutral | probe Secret on both stacks | met for a probe (O13) |
| L3 Git with deploy key, verify by push and sync | install push, upgrader push, Argo revision match | met (O6, O9); two-writer race found (F-h) |
| L4 Caddy front door, own TLS, 5432 route | LE cert, psql over TLS SNI | met (O4); 5432 through the name in every gate's install (d48tfk) |
| L5 backup volume, rsync and pg_dump folders | none | not exercised |
| L6 DNS checks | public name to Caddy's address, at install's end | met on Argo CD and Flux (d48tfk) |
| L8 supervisor | shell stand-in stop/start | principle met (O12); not built |
| L9 registry override | authed mirror pull | positive met (O14); negative inconclusive |
| L10 Caddy LoadBalancer | k3s ServiceLB address on 80/443/5432 | met on k3s (O4); MetalLB not tried |
| L11 parity | env keys per service equal Compose; generated Caddyfile unchanged | met (O2) |
| L13 Caddy told once | admin `/load` push, restart reverts | met (O11) |
| Minimal stack = Flux | Flux box install and Git upgrade to e48c11f0 | met (O10, O15) |
| Partner stack | same k3s 1.37 and Argo CD as the Argo box; Traefik passthrough and namespace-only access not yet run | partly (O1-O9 on the same distribution) |

### What was observed working

| # | Observed | Evidence |
|---|---|---|
| O1 | Branch CI publishes every image for a branch commit, plus `statbus-migrate`. Images are commit-tagged, so branch builds never touch master's tags. | images runs for 07ad20a3e, 105b60eb4, bccdce0a7 fully green; later runs (5d4edfde onward) published all six images but failed the `seed` job (F-g) |
| O2 | The chart runs our own generated configuration unchanged: each container gets exactly the environment `docker compose config` gives it (21/23/5/15/11 keys for app/db/proxy/rest/worker), and Caddy runs the Caddyfile `sb config generate` wrote. Service names match Compose (`db`, `rest`, `app`, `proxy`), so the Caddyfile needed no edit. | `ops/k8s-install.sh render`; parity principle L11 holds in practice |
| O3 | `sb migrate up` in a Job applied all 499 migrations (including the dbseed CSV ones), and `sb users create` created the admin. | migrate Job logs |
| O4 | Caddy as a `LoadBalancer` Service got the box IP on 80/443/5432 from k3s ServiceLB, obtained a real Let's Encrypt certificate itself, and the PostgreSQL TLS+SNI route on 5432 accepted `psql` from outside (`sslnegotiation=direct`). L4 and L10 hold. | issuer `Let's Encrypt YE1`; `psql ... port=5432` returned rows |
| O5 | Admin login through the public HTTPS URL, cookie auth, REST and the Next.js app all work. | `/rest/rpc/login` `is_authenticated: true` |
| O6 | Argo CD deploys from a site repo in an in-cluster Git server (Soft Serve) reached with an SSH deploy key. | Application `statbus` Synced Healthy |
| O7 | Upgrade by Git commit: a one-line `commitShort` change, pushed with the deploy key, was seen by Argo in 1 s after a refresh annotation; the new migrate Job applied exactly the new migration; data written before the upgrade survived; login worked after. | 105b60eb -> 5d4edfde, `k8s_probe` row kept, 500 migrations |
| O8 | PostgREST survived the database restart on upgrade without help: it lost the listener, retried, reconnected and reloaded its schema cache. Field report item 9 (PGRST202) did not recur because the chart restarts nothing out of order. | rest logs "Schema cache loaded 194 Relations" |
| O9 | An in-cluster upgrader stand-in (a Job with ServiceAccount `statbus-upgrader`) did the whole L3 flow: clone, commit the version, push, refresh Argo, wait for that exact commit Synced/Healthy/Succeeded (142 s). Its Role allows only `get`/`patch` on the Application named `statbus`; `kubectl auth can-i` confirms it cannot touch other apps, Deployments, or Argo's secrets. | upgrade-to-e48c11f0 Job |
| O10 | Flux runs the same chart from the same kind of site repo (GitRepository + HelmRelease): 500 migrations, login, Let's Encrypt certificate. | Flux box |
| O11 | L13 works: one `POST /load` to Caddy's admin API swapped the running config to a 503 maintenance site with no restart; a pod restart came back on the normal config (so the upgrader re-pushes after a restart, as designed). | probe pod |
| O12 | L8 works in principle: with PID 1 a supervising process and PostgreSQL its child, `pg_ctl stop -m fast` stopped PostgreSQL while the container kept running (0 restarts), the data directory was there to copy, and `pg_ctl start` brought it back. | probe pod |
| O13 | L2 works on both stacks. Flux: a SOPS-encrypted Secret in the site repo, decrypted by Flux's own `sops-age` decryption. Argo: the tool-neutral path, sops-secrets-operator holding the age key; Argo synced the still-encrypted `SopsSecret` and the operator produced the plain Secret, so Argo never saw plaintext. Only ciphertext is in Git. | `sops-probe` Secret present on both boxes |
| O15 | Flux upgrade through Git: a version commit to the Flux site repo plus a GitRepository reconcile request made the HelmRelease Ready in 11 s; the migrate Job ran, data kept. Login returned 502 for about 2.5 minutes after the database restart while PostgREST's reconnect backoff ran, then 200. The upgrader's health gate must wait for PostgREST `/ready`, as the Compose upgrader already does. | Flux box |
| O14 | L9 positive path: our images for one version, copied with `crane` into an authenticated `registry:2` mirror (anonymous access returns 401), were pulled by pods from the mirror address with a pull secret and ran. The k3s node needed a `registries.yaml` entry because the mirror was plain HTTP. | regtest pods |

### Problems found, and what each needs

| # | Found | Where the fix belongs |
|---|---|---|
| F-a | **setuid `gosu` hangs under containerd's default AppArmor profile** on Ubuntu 26.04 (kernel 7.0): the db container spins at 100% CPU in `sched_yield` and never starts PostgreSQL. Works without that profile (plain containerd, Docker, privileged, or `appArmorProfile: Unconfined`); `setpriv` works under the profile; gosu 1.19 also hangs. The prototype sets Unconfined on the db pod. | Image: drop to the postgres user without setuid gosu (`setpriv`, or the supervisor of L8 doing it). Likely to bite the partner's Ubuntu cluster too. |
| F-b | Baked `POSTGRES_APP_DB=statbus_dev` in the db image made `sb` refuse (field report A2, reproduced). The Job unsets it. | Image (design C3). |
| F-c | `sb` reaches the database only through `CADDY_DB_BIND_ADDRESS`/`CADDY_DB_PORT` in `.env` (the host-bound plaintext port); the installer rewrites them to `db:5432` for the Job. `sb users create` needs `.users.yml` and `.env.credentials` as files. | `sb` container mode (design C1). |
| F-d | `.env` takes `COMMIT_SHORT` and `DB_MEM_LIMIT` from the machine that ran `sb config generate` (the laptop's commit and 15.6 GiB). | `sb k8s install` must name the release and size memory for the cluster. |
| F-e | A Job is immutable, so changing it in place fails on `helm upgrade`; and a Job no longer rendered leaves Argo OutOfSync. Fixed by naming the Job after the version and making it an Argo `Sync` hook (wave 1, `BeforeHookCreation`): runs once per sync, Synced afterwards. A TTL instead loops with self-heal. | Chart (done). |
| F-f | No pre-upgrade backup, read-only window or maintenance page happened: Argo just rolled the pods, and users saw a short outage while the database restarted. | The upgrader (L8 snapshot, L13 maintenance push) before it commits the version. |
| F-g | The branch's `seed` CI job fails because a prototype migration without regenerated `app/src/lib/database.types.ts` breaks the seed round-trip check. Harmless for the prototype (every image the chart needs is published), but means branch migrations need the normal doc/db and types regeneration to keep CI green. | Process. |
| F-h | The site repo has two writers, people and the upgrader. A person's push was rejected (non-fast-forward) right after the upgrader's version commit. | The upgrader rebases and retries a bounded number of times, never force-pushes; it edits only the version line, so rebases stay conflict-free. |
| F-i | **A bad version takes the whole site down and does not recover by reverting Git.** Committing a version with no images: Argo replaced db, proxy and worker, all stuck in ImagePullBackOff, Caddy gone, site unreachable. The sync operation waited for health with no timeout. Reverting the commit was ignored because the stuck operation blocked any new sync; recovery took `argocd app terminate-op`, a new sync, and deleting `db-0` by hand, because a StatefulSet does not replace a pod that never became Ready (the db StatefulSet uses the defaults `podManagementPolicy: OrderedReady`, `updateStrategy: RollingUpdate`, confirmed on the live object). After that: Healthy, login, data intact. | The upgrader: verify every image exists before committing (today's Compose preflight already does), bound the sync with a timeout, and on failure terminate the operation, revert, and replace a stuck StatefulSet pod. This is the recovery contract, required on Kubernetes, not optional. The preflight alone would have prevented this case: a manifest lookup of the five images (`app`, `worker`, `db`, `proxy`, `migrate`) finds 5/5 for `e48c11f0` and 0/5 for `deadbeef`. |

### Lock-in points (where Argo CD and Flux need different code)

1. **Values layering.** Argo's `helm.valueFiles` layers the site file over the chart's `values.yaml`; Flux's `valuesFiles` from a Git chart replaces it (nil pointer until `./chart/values.yaml` is listed first). Avoid by having the chart tolerate absent values, and by `sb k8s install` writing the Flux list.
2. **Ordering of the migrate Job.** Argo honours hook and sync-wave annotations; Flux runs a plain `helm install`, where those annotations do nothing (Helm's own hook annotations would apply instead). Both worked here only because the Job's init container waits for `pg_isready`. The Job must stay self-ordering (wait for the database) so neither tool's ordering is required.
3. **Refresh after a push.** Argo: annotate the Application `argocd.argoproj.io/refresh`. Flux: annotate the GitRepository `reconcile.fluxcd.io/requestedAt`. One small adapter in the upgrader, each needing `patch` on one object.
4. **Repository credentials.** Argo takes `insecure: true` or known hosts in its repository Secret; Flux requires `known_hosts` in the GitRepository Secret.

### Decisions to check (now answerable from evidence)

1. **D1, migrate image.** Publish `statbus-migrate` (db image + sb + migrations + dbseed) per commit and release, as the prototype does? It worked unchanged on both stacks.
2. **D2, gosu.** Fix F-a in the db image for all runtimes (replace setuid gosu), or ship the chart with AppArmor Unconfined on the db pod? The first also removes a latent risk on Docker hosts with stricter profiles.
3. **D3, config path.** Keep "the chart reads what `sb config generate` produced" (O2, strongest parity), with `sb k8s install` turning those files into Secrets/ConfigMaps, instead of a values file that re-types every setting?
4. **D4, Git server default.** The in-cluster Soft Serve worked as the site repo for both tools with one deploy key. Default to it (site may mirror out), or default to the site's own Git with a deploy key?
5. **D5, upgrader placement.** O9 shows the upgrader can run as an ordinary in-cluster workload with very narrow rights. Confirm: a one-replica Deployment running `sb upgrader`, Role limited to its own Application/GitRepository.
6. **D6, order inside an upgrade.** Proposed from the probes: push maintenance to Caddy (L13) -> read-only window -> supervisor snapshot (L8) -> commit version -> wait for that commit healthy -> push normal Caddy config -> lift read-only; on failure, revert the commit and supervisor restore. Agree before building it?

## How to read the rest of this sheet

Each section lists what the standalone install does today, what replaces it on Kubernetes, the mechanisms available out of the box, what we would have to build, and the questions for the owner (marked **Q**). Options are numbered so answers can cite them (for example "U3, with backup B2").

## 0. Field report summary

A partner's attempt with an AI-written chart reached a working login after ten iterations on Argo CD 3.3 and Kubernetes 1.34. The failures split in two:

- **StatBus assumes a host checkout.** No image has `migrations/` + `dbseed/` + `sb` + `psql`. The db image bakes `POSTGRES_APP_DB=statbus_dev`. `sb` reads `.env`, `.env.credentials` and `.users.yml` only from the project folder. PostgREST needs a schema reload after migrations. `JWT_SECRET` must match in PostgREST and in `auth.secrets`.
- **Chart craft.** Template syntax, YAML lists, numbers rendered as `2.592e+06`, passwords regenerated on every Argo sync because Argo renders with `helm template` (no `lookup`), and runtime git clone plus registry egress.

An official chart tested in CI removes the second group. The first group needs StatBus changes (section 3).

## 0b. Principles taken from the partner's working chart

Their final chart (about 1000 lines: db StatefulSet, rest/app/worker/proxy Deployments, Ingress, Secret, migrate hook Job) is a sound starting shape. What it gets right, and what it shows we must own:

**Keep (adopt as chart principles)**
- P1. One Kubernetes object per Compose service, same names (`db`, `rest`, `app`, `worker`, `proxy`), so docs and logs read the same on both paths.
- P2. Images addressed by commit (`commitShort`) with one global `image.registry`, so a site can mirror our images into its own registry. Air-gapped or mirrored registries are a first-class case.
- P3. Derived names: app DB, app user and notify user default to `statbus_<slot>`, like `sb config generate` does.
- P4. Worker fixed at one replica with `Recreate` strategy (single task queue).
- P5. PostgREST probes on the admin port (`/ready`, `/live`) with the admin port never exposed through the Service or Ingress, matching our loopback-only rule.
- P6. Database: PGDATA in a subdirectory of the PVC (initdb refuses `lost+found`), memory-backed `/dev/shm`, generous `startupProbe` for first init, tuning values passed as the same `DB_*` variables `start-postgres.sh` reads.
- P7. Caddy kept in-cluster for cookie-to-Authorization and `/rest` routing, TLS at the Ingress, Ingress points only at the proxy.
- P8. Config files hashed into a pod annotation so a config change restarts the pod.

**Fix (they reveal gaps an official chart must close)**
- F1. **No copied files.** They copied `postgresql.conf`, `pg_hba.conf` and `start-postgres.sh` byte for byte and hand-translated the Caddyfile. The copies are identical today and drift tomorrow. The Caddy copy already dropped `/monitor`, the maintenance page and the upgrade-log routes. The chart must be generated from, or live next to, the repo sources so CI keeps them identical (for example the chart lives in this repo and `.Files.Get` reads the real files, or the images carry the config and the chart mounts nothing).
- F2. **No hand-copied env lists.** Their PostgREST env omits `PGRST_DB_TX_END` that `docker-compose.rest.yml` sets. Env per service should come from one definition shared by Compose and the chart (or a CI check that compares rendered chart env with Compose env).
- F3. **Secrets never in values files.** Their values file held real-looking passwords and seed-user credentials in plain text in a Git repo that Argo reads. The chart must reject inline secrets under Argo (or not offer them) and take `existingSecret` / External Secrets only. Seed users likewise from a Secret.
- F4. **Value hygiene.** A stray leading space in a registry value and a missing quote in a password were only caught at sync time. Ship a `values.schema.json` so `helm lint` and Argo reject bad values before anything runs.
- F5. **Version identity.** `appVersion: master` and a separate migrate tag that differed from `commitShort` let image and migration versions disagree. One version input must drive every image, the migrate Job and `PUBLIC_STATBUS_VERSION`.
- F6. **Hooks under Argo.** Helm `post-install/post-upgrade` hooks become Argo PostSync, so migrations run after the app started (cause of PGRST202). Use Argo-native ordering (section 2 and R2).
- F7. **Backups absent.** Their README says to back up the PVC yourself. The official chart needs a documented backup (section 4).
- F8. **Health beyond TCP.** The app probe is only a TCP check. Use the same functional probe as the upgrader's health gate.

## 1. What the standalone host does today, and what owns it on Kubernetes

| Host responsibility today | Where it lives | Kubernetes owner (proposed) | Gap |
|---|---|---|---|
| Keep services running, restart on crash | Docker restart policy, systemd `statbus-upgrader@` unit | Deployments and StatefulSet controllers, liveness/readiness probes | none |
| Generate `.env` from `.env.config` + `.env.credentials` (`sb config generate`) | host files | Helm values + Secrets rendered to env | `sb` must read env without files (C1) |
| Discover new releases, offer them in the UI (`public.upgrade` rows `available`) | upgrader poll loop | an in-cluster upgrader Deployment (keeps discovery) or none | see section 2 |
| Schedule upgrade from UI or `./sb upgrade schedule` (row `scheduled` + `NOTIFY`) | database + upgrader | same database row, different executor | section 2 |
| Pre-flight: signature, downgrade guard, disk | upgrader | upgrader or a PreSync Job | signature check of chart/images (cosign) |
| Maintenance mode + read-only window | upgrader, Caddy maintenance page | PreSync Job sets read-only; maintenance via proxy flag | maintenance page not ported |
| Stop services, DB snapshot | `docker compose stop`, rsync of volume | scale to zero (PreSync) + VolumeSnapshot or `pg_dump`/CNPG Backup | section 4 |
| `git checkout` + binary swap + `exit 42` | host | not needed: images are immutable per version | none |
| `docker compose pull`, start db, `migrate up` | upgrader | Argo sync of new chart version, migrate Job hook | migrate image (C2) |
| Health gate, serve-proven completion | upgrader | Argo health + PostSync smoke Job that marks the row `completed` | write-back to `public.upgrade` |
| Rollback to snapshot, `rolled_back`/`failed`/park | upgrader | SyncFail hook or upgrader-driven restore + Argo rollback to previous revision | section 4 |
| Slack callback (`UPGRADE_CALLBACK`) | upgrader | Argo Notifications, or the Job calls the callback | choice |
| `./sb monitor`, `/monitor` endpoint | upgrader cache | in-cluster upgrader or a CronJob; same `/monitor` route | section 6 |
| Backups (kept backups, snapshot archive) | host disk | VolumeSnapshots, CNPG/Barman to object storage | section 4 |
| TLS certificates | Caddy / provided files | Ingress + cert-manager, or site-provided Secret | none |
| Public Postgres 5432 with TLS SNI | Caddy layer4 | TCP route (Gateway API TLSRoute, ingress TCP map) or omitted | Q |
| Logs to Seq | compose | stdout to cluster logging; optional Seq Deployment | Q |

**Q1.1** Do we keep a long-running in-cluster `sb upgrader` at all (discovery, monitor, orchestration), or does Argo plus Jobs replace it entirely? *Decided: the long-running upgrader pod runs `./sb upgrade service` (Current state).*

## 2. The central problem: who executes an upgrade the user clicked in the UI

Today: the admin UI (`app/src/app/admin/upgrades/`) sets `scheduled_at` on a `public.upgrade` row, the trigger `upgrade_notify_daemon_trigger` sends `NOTIFY upgrade_apply`, the upgrader on the host (which LISTENs on `upgrade_apply` and `upgrade_check`) claims the row and orchestrates Docker. This database half works unchanged in a cluster; only the executor is missing. On Kubernetes there is no host, and with Argo CD **Git (or the Application spec) is the source of truth**. Anything that changes the running version behind Argo's back is reverted by self-heal. So the upgrade must end up as a change to what Argo deploys.

What tells Argo which version to run, from most to least GitOps:

| Lever | Where version lives | Who may change it |
|---|---|---|
| Git values file (`chartVersion`/`image.tag` in site repo) | site Git repo | anyone with push rights to that repo |
| `Application.spec.source.targetRevision` (chart version from OCI/Helm repo) | Application object in `argocd` namespace | Kubernetes RBAC `patch applications.argoproj.io`, or Argo API token with `applications, update` |
| `Application.spec.source.helm.parameters` override | Application object | same as above |
| Argo CD API `sync` with revision | Argo server | Argo account/project role with `sync` |

### Options

- **U1. Upgrader patches the Argo Application (recommended to evaluate first).** An in-cluster `sb upgrader` Deployment LISTENs as today. On `scheduled`, it runs pre-flight, takes the backup, then patches `spec.source.targetRevision` of its own Application (or a Helm parameter) and watches `status.sync`/`status.health` and `status.operationState` until done, then writes `completed`/`rolled_back`. Privilege: a ServiceAccount with a namespaced Role allowing `get, patch` on exactly one named `applications.argoproj.io` resource in the `argocd` namespace (`resourceNames: [statbus-<slot>]`). Verified in Kubernetes RBAC docs: `resourceNames` restricts get/patch/update to that instance; a restricted `watch` must use a `metadata.name` field selector; top-level `create` cannot be name-restricted. Alternative: an Argo CD local account with an API token restricted by Argo RBAC to `applications, get|update|sync, <project>/statbus-<slot>`. Caveat: if the Application itself is managed from Git (app-of-apps), self-heal on the parent reverts the patch; the site must leave `targetRevision` unmanaged (`ignoreDifferences`) or use U2.
- **U2. Upgrader commits to the site's Git repo.** Same flow, but the upgrader commits the new version into the values file (the Argo CD Image Updater model with git write-back) or opens a pull request. Pure GitOps and audit trail; needs a deploy key or GitHub App per site, and site repos differ (GitHub, GitLab, internal Gitea).
- **U3. Argo CD Image Updater as the executor.** Off-the-shelf controller that watches registries and writes new tags via Argo API or git write-back. Fits automatic channel following (dev canary), but does not understand our UI scheduling, backups, read-only window or migrations as one transaction. Probably only useful as a building block or for dev.
- **U4. Helm directly from inside the cluster (no Argo).** An upgrader with a ServiceAccount that can run `helm upgrade` against its own release (Helm stores release state in Secrets in the namespace; needs broad namespaced rights: create/update every resource kind the chart owns). Fights Argo if Argo also manages it, so only valid for sites without Argo. Mirrors today's model most closely.
- **U5. Operator / CRD.** A `StatbusInstallation` custom resource with `spec.version`; a StatBus operator (Go, controller-runtime, reusing `cli/` code) reconciles backup, read-only window, migrate, rollout, health, rollback. Argo manages the CR from Git; the UI writes `spec.version` (or `public.upgrade` and the operator mirrors it). Most robust, most work, and the natural place for our recovery contract (park, one-shot, rollback).
- **U6. Argo Workflows / Argo Rollouts.** Argo Workflows can run a multi-step DAG (backup, migrate, verify) triggered by Argo Events from a webhook or a Postgres NOTIFY bridge. Rollouts adds analysis-gated rollouts. Extra components to install on every site.
- **U7. Argo CD extensions.** UI extensions (React, shown in the Argo UI) and proxy extensions (Argo server forwards to a backend service with Argo's auth and RBAC). Lets us add a "StatBus upgrade" tab in Argo itself, but the action still needs U1/U2/U5 behind it. Config Management Plugins (CMP) only change how manifests are rendered, not orchestration. Resource actions (Lua custom actions) can expose buttons like "restart" or "set version" on a resource, executed by Argo with its own rights; a custom action on our CR or Deployment is a cheap way to trigger U5. Verified in the Argo docs: a Lua action may `patch` only its source resource and may `create` new resources (for example a Job, as the built-in CronJob `create-job` action does), and created resources must be allowed by the AppProject. So an "Upgrade StatBus" action on a CronJob template can launch an upgrade Job with its own ServiceAccount.
- **U8. Manual only.** The UI shows "new version available" with instructions; the site operator bumps the chart version in Git. Simplest, safest, loses one-click upgrade.

**Q2.1** Is one-click upgrade from the StatBus UI a requirement on Kubernetes, or is U8 (operator bumps Git) acceptable for v1?
**Q2.2** If one-click: U1 (patch Application), U2 (git write-back), or U5 (operator)? Do we accept a privileged ServiceAccount in the `argocd` namespace?
**Q2.3** Must we support sites that run Helm without Argo (U4)?
**Q2.4** Is the recovery contract (one-shot, read-only window, snapshot rollback, park) a requirement on Kubernetes, or do we accept Argo's model (failed sync, manual rollback)?

*Q2.1-Q2.4 decided: one-click upgrade from the UI, by Git commits to the site repository (L3), on Argo CD and Flux only (L1), with the server's recovery contract (Current state).*

### Privileges each option needs

| Option | Kubernetes rights | External rights | Blast radius |
|---|---|---|---|
| U1 | `get,patch` one named Application in `argocd`; `get,list,watch` pods/jobs in own namespace | none | can point own app at any chart revision allowed by the AppProject `sourceRepos` |
| U2 | read-only in own namespace | write to site Git repo | can change anything in that repo path |
| U4 | create/update/delete all chart kinds in own namespace, read/write Helm release Secrets | none | full control of own namespace |
| U5 | operator ClusterRole or namespaced Role for its kinds + VolumeSnapshots | none | full control of own namespace |
| U7 actions | Argo server's own rights, gated by Argo RBAC | none | as configured |

Mitigation common to all: AppProject restricts `sourceRepos` to the site repository and destinations to the StatBus namespace; target commits are signed and verified (Q7.1: no chart registry). As built, the upgrader verifies signed targets; the Application uses project `default`, so the AppProject restriction is the cluster team's choice.

### Open: where the upgrader runs and how it shares state with Caddy

Today on a server the upgrader writes `$HOME/statbus-maintenance/active` (bind-mounted into Caddy as `/statbus-maintenance`; Caddy's `@maintenance` matcher serves the maintenance page with 503 while it exists) and the progress log under `tmp/` (served by Caddy as `/upgrade-progress.log` and `/upgrade-logs/*`). In the cluster these need a home both can reach. Candidates:

- **K-A. Upgrader as a long-running pod, sharing a volume with Caddy.** Simple translation, but a normal (ReadWriteOnce) volume can be shared only by pods on the same machine, which pins upgrader and Caddy together; ReadWriteMany needs NFS-like storage that many sites lack.
- **K-B. Upgrader as a sidecar container in the Caddy pod.** One pod, a shared `emptyDir` for the marker and progress log; no cross-machine storage. Survives as long as the pod does; the upgrade row in the database stays the durable record, and a restarted pod rebuilds the marker from it.
- **K-C. No shared files: Caddy asks.** Maintenance state is read from the database or the upgrader over HTTP (Caddy `reverse_proxy` to the upgrader for `/upgrade-progress.log`; the maintenance matcher replaced by a request to an endpoint). Removes shared storage entirely, changes the Caddy templates on both paths.

The upgrader also needs: the database (network, as today), the supervisor's command port (L8, network), the site repo deploy key (Secret), and `patch` on its own Argo Application or Flux GitRepository for the refresh (L3). None of these need a shared disk; only the Caddy-facing files do.

**Decided: K-C** (L12), because K-B's two-container pod has no Compose equivalent (L11). Remaining design for K-C:

- **How Caddy learns maintenance is on.** Option M1: Caddy `forward_auth` to the upgrader on every request (200 lets the request through, 503 returns the maintenance page). Exact and immediate, but every request depends on the upgrader answering, so it must fail open (if the upgrader is unreachable, serve normally) or the upgrader becomes a single point of failure. Option M2: Caddy proxies as usual and only on upstream failure (`handle_errors` for 502/503/504) asks the upgrader for the maintenance or progress page. No per-request dependency, but the read-only window starts before the app stops, so for that short interval users get the normal app (whose writes are refused) instead of the maintenance page. M1 with fail-open is closer to today's behaviour.
- **Progress log and `/upgrade-logs/*`**: plain `reverse_proxy` to the upgrader's HTTP port.
- **Where the upgrader lives.** Kubernetes: a Deployment with one replica (its own workload, per L11). Standalone today: a systemd service on the host, outside Compose, because it orchestrates Docker itself (binary swap, `exit 42`). Caddy reaches it at the host gateway (`host.docker.internal:host-gateway`). This is the one place the topologies differ, and it is inherent: on a server something outside the containers must restart them; in a cluster Kubernetes does that. Named here per L11.

**Q2.6** M1 (forward_auth, fail open) or M2 (on upstream error)? *Decided otherwise: the server's maintenance marker in a shared folder, the same Caddyfile (L12).*

## 3. Changes StatBus itself needs (independent of the option chosen)

- **C1. Container-mode configuration.** `sb` reads all settings from environment variables when no project folder exists (no `.env`, `.env.credentials`, `.users.yml` fabrication). Users from a mounted file or env path for `sb users create`.
- **C2. A published migrate image per commit and release** (or `statbus-sb` image extended) containing `sb`, `psql`, `migrations/`, `dbseed/`. Built in `images.yaml`, multi-arch.
- **C3. Database image defaults.** Remove baked `POSTGRES_APP_DB=statbus_dev` from the runtime image or make `sb` derive it consistently.
- **C4. PostgREST schema cache after migrations.** `sb migrate up` already sends `NOTIFY pgrst, 'reload config'; NOTIFY pgrst, 'reload schema'` when it applied migrations (`cli/internal/migrate/migrate.go`, best effort). The partner still saw PGRST202, so the NOTIFY was likely lost while PostgREST was not listening (crash-looping before roles/schema existed). Fix by ordering (C5) rather than another NOTIFY; to verify in R3.
- **C5. Startup gating.** App, rest and worker wait for the schema at the expected version (init container or readiness check calling `release_identity`) instead of crash-looping.
- **C6. JWT secret single source.** `auth.secrets` and PostgREST read the same Secret; rotation procedure documented.
- **C8. Single source for service config (from F1, F2).** Compose files and chart templates render from one description of each service's env, config files and routes, or CI diffs the rendered chart against Compose.
- **C7. Numbers and strings.** Chart renders every numeric env as a quoted integer; CI renders the chart and greps nothing, but the login test proves it.

**Q3.1** Is C1 acceptable as a general `sb` change (also simplifies Docker-only installs)? *Decided otherwise: the upgrader pod keeps the site's files in its checkout, as a server does (L2, L11); no environment-only mode.*

## 4. Database, backup and rollback

- **D1. Our `statbus-db` image as a StatefulSet** (what the partner runs). Simple, same extensions as standalone. Backups are ours to build: `pg_dump` Job to a PVC or object store, or CSI VolumeSnapshot of the PVC with Postgres stopped or in backup mode.
- **D2. CloudNativePG operator** with our image as `imageName`. Gives declarative `Backup`/`ScheduledBackup` (VolumeSnapshot or Barman object store), point-in-time recovery, and fencing. Rollback = new cluster from snapshot, which changes service endpoints; needs design.
- **D3. External managed Postgres.** Site provides it; we need superuser-ish rights for extensions and roles. Probably unsupported because of our extension set.

Upgrade backup mechanism on Kubernetes: **B1** VolumeSnapshot before migrate (fast, needs CSI snapshot class, restore = new PVC), **B2** `pg_dump` PreSync Job (portable, slow on large DBs), **B3** CNPG `Backup` resource.

**Q4.1** D1 or D2? **Q4.2** Which backup mechanism is the pre-upgrade snapshot, and is restore automatic (SyncFail) or manual? *Built: D1, our db image as a StatefulSet; the snapshot is the server's rsync copy with the db stopped, restored automatically on a failed upgrade (L5, L8).*

## 5. Configuration and secrets

- Values: domain, slot code, deployment mode, ingress class, TLS secret name, resources, storage class and size, image registry, channel.
- Secrets: `JWT_SECRET`, Postgres admin/app/authenticator/notify passwords, `SEQ_API_KEY`, initial admin user. Under Argo the chart must not generate them (`lookup` is unavailable in `helm template`). Supported inputs: `existingSecret`, External Secrets Operator, Sealed Secrets, SOPS via a CMP.
- **Secrets in Git with SOPS + age (recommended to evaluate first).** The site repo stores a SOPS file encrypted with an age public key; only the cluster holds the age private key. Three ways to decrypt:
  - S1. **In-cluster operator** (for example sops-secrets-operator or the Flux kustomize-controller's built-in SOPS): Argo applies the still-encrypted resource, the operator writes a normal Secret, the chart reads it via `existingSecret`. Argo never sees plaintext. Preferred, and it keeps the chart independent of the GitOps tool: the chart only knows a Secret name, so Argo, Flux and plain `helm install` all work with the same chart. (Flux's built-in decryption ties secrets to Flux; a standalone operator works under all three.)
  - S2. **helm-secrets plugin in the Argo repo-server**: Argo decrypts while rendering. Works, but plaintext passes through the repo-server and its manifest cache; Argo's secret-management docs advise against render-time injection.
  - S3. **Sealed Secrets or External Secrets Operator**: same separation without SOPS (cluster-held key, or an external vault).
  - Requirement for all: the age private key is backed up outside the cluster; losing it loses the site's secrets. The same SOPS+age file could later replace `.env.credentials` on standalone hosts, giving one secret format for both paths.
- **Q5.3** Adopt SOPS+age with S1 as the supported secret path, with `existingSecret` as the generic fallback? *Decided otherwise: SOPS + age decrypted by StatBus, no in-cluster operator (L2).*
- **Q5.1** Map every `.env.config` and `.env.credentials` key to value, Secret, or not applicable (to be produced as a table from `cli/internal/installinput/config.go`). *Built: the settings are the server's files, rendered into Secrets whole; the inputs are listed in the [install guide](../kubernetes-install.md).*
- **Q5.2** Do we ship a `sb k8s secrets` helper that prints a ready Secret manifest, replacing `sb config generate` for this path? *Decided: no; `./sb install` runs `sb config generate` and seals the result (L2).*

## 6. Monitoring and notifications

Today: `./sb monitor`, public `/monitor` (200/503), Zabbix/Nagios/Uptime templates, Slack via `UPGRADE_CALLBACK`.

- `/monitor` keeps working if its data source runs in-cluster (upgrader Deployment or a small monitor sidecar).
- Kubernetes-native: liveness/readiness probes, kube-state-metrics, optional Prometheus `ServiceMonitor` and alert rules shipped in the chart.
- Argo Notifications covers sync failed/succeeded/health degraded to Slack, email or webhook.
- **Q6.1** Which monitoring do we promise on Kubernetes: `/monitor` only, or also Prometheus metrics and Argo Notifications templates? *Decided (owner, 2026-12-22): StatBus promises `/metrics` alongside `/monitor`, on a server and on Kubernetes. The path is the one Prometheus scrapes by default; both serve the same reading ([monitoring](../monitoring.md), gz4hf7). Argo Notifications templates are not built.*

## 7. Chart packaging, release and supply chain

- Chart in this repo (`helm/statbus/`), version = StatBus release version, `appVersion` = commit.
- As built: no chart registry. The chart travels in the version's tagged tree; the install copies `helm/statbus` of that version into the site repository, and the upgrader takes it from the target commit ([install guide](../kubernetes-install.md)). The earlier proposal was an OCI artifact on ghcr signed with cosign.
- Channels map to chart versions: stable tags, prerelease tags; per-commit charts for dev.
- **Q7.1** OCI on ghcr, or also a classic `index.yaml` Helm repo on GitHub Pages for older tooling? *Decided (owner, 2026-12-21): no chart registry.* A registry would be a second upgrade channel beside the upgrader, which already takes the chart from the target commit with its backup, migrations and rollback.

## 8. Release gates and testing

New rung(s) for the release ladder (`doc/release-ladder.md`):

- **G1. Chart lint/render** on every commit: `helm lint`, `helm template` with sample values, `kubeconform` schema check. Cheap, GitHub runner.
- **G2. kind or k3s smoke on a GitHub runner:** install Argo CD, apply an Application pointing at the per-commit chart, wait Healthy, log in through the Ingress, run the same functional probe as the health gate.
- **G3. Upgrade smoke:** install previous stable chart, upgrade to candidate through the chosen upgrade path (section 2), verify data intact and login.
- **G4. Real guest:** Ubuntu LTS LXD guest on the existing fleet host, k3s (or kubeadm) + Argo CD, same as G2/G3, to match what partners run. Extends the existing LXD scenario family rather than a new harness.
- **G5. Failure arcs (later):** migrate Job killed, failing migration, rollback from snapshot.

### Development box and its path into the release ladder

Design by doing: a dedicated Kubernetes box alongside the existing bench box and manual box (`ops/bench-box.sh`, `ops/manual-box.sh`).

- **K1. `ops/k8s-box.sh <argo|flux>` (development, exists).** Two Hetzner servers side by side, `statbus-k8s-argo` and `statbus-k8s-flux`: clean Ubuntu 26.04, k3s, Helm, sops, age (cluster key generated on the box), then Argo CD or Flux (Flux also gets the age key as `sops-age`). Commands: up, ssh, ui (Argo), kubeconfig, rebuild, down, status. First Argo box provisioned 2026-12-01 in about two minutes: k3s v1.37.2, Argo CD v3.6.3, Helm v3.22.1, sops 3.13.3. The chart and the upgrade executor are developed against both.
- **K2. Guest type.** Kubernetes inside an LXD *container* is possible (k3s and MicroK8s document it) but needs a privileged container with nesting, `/dev/kmsg`, relaxed AppArmor and kernel modules loaded on the host, which couples tests to the host kernel. An LXD *virtual machine* (`lxc launch --vm`) runs Kubernetes unmodified, and LXD snapshots and copies work for VMs, so the checkpoint-tree model (base, installed, forks) carries over. Proposed: LXD VMs on the existing fleet host, no separate CI box, unless the fleet host lacks nested virtualisation or memory (a k3s + Argo + StatBus guest needs roughly 4 vCPU and 8 GB).
- **K3. Promotion to a rung.** Once the design is settled, K1's steps become an LXD scenario family: base checkpoint (Ubuntu + k3s + Argo), install checkpoint (previous stable chart), forks for G3 upgrade and G5 failure arcs, driven by `release-fleet-orchestrator.yaml` like rungs 4 to 8.

### GitOps tool choice

The chart is the contract; any Helm-capable GitOps tool can deploy it. Candidates, all open source, CNCF graduated or widely used, and written in Go:

| Tool | Footprint | Strengths | Weak points for us |
|---|---|---|---|
| Argo CD | several pods (server, repo-server, application-controller, redis, optional dex/notifications); "core" install drops UI/API server | most common, UI operators like, hooks/waves, resource actions, extensions; what the partner runs | heavier; Helm rendered via `helm template` (no `lookup`, Helm hooks mapped to Argo hooks) |
| Flux CD | a few small controllers (source, helm, kustomize, notification), no UI | lean, runs real `helm install/upgrade` (Helm hooks and `lookup` behave natively), built-in SOPS+age decryption | no built-in UI; different object model (`HelmRelease`) |
| Rancher Fleet | controller + agent | scales to many clusters | tied to the Rancher ecosystem; less relevant for single-site installs |

Argo CD is the right primary target because partners choose it. Flux is the lean alternative and a useful second check: if the chart works under both, it is not relying on Argo quirks. k3s (single Go binary, CNCF certified Kubernetes) is the lean distribution for the box and the gate. "Argo compatible" in practice means: chart renders with `helm template`, uses Argo hook annotations where ordering matters, and takes secrets via `existingSecret`.

**Q8.3** Primary target Argo CD, with plain Helm and Flux as secondary checks? *Decided: Argo CD and Flux only, no plain Helm (L1).*
**Q8.4** LXD VMs on the existing fleet host for the Kubernetes rung, or a separate box? *Decided: one machine per stack, apart from the LXD ladder (Strategy).*

**Q8.1** Which Kubernetes distribution do we test and recommend: k3s (single node, simple), kubeadm, MicroK8s (Ubuntu snap)? **Q8.2** Is G2 on GitHub runners enough for prerelease, with G4 required for stable? *Decided: k3s; the gates run on one k3s box per stack ([test/k8s](../../test/k8s/README.md), Strategy).*

## 9. Install guide and partner experience

### 9a. Keeping Compose and the chart in step (practical start)

What exists: five Compose services (`app`, `db`, `proxy`, `rest`, `worker`), all values from the `.env` that `sb config generate` writes; `docker compose config --format json` already renders the whole stack as data (verified: 21, 23, 5, 15 and 11 env entries). Caddyfiles are rendered by `sb config generate` from `caddy/templates/*.caddyfile.tmpl`. Postgres config files are bind-mounted from `postgres/`.

Options:
- **Y1. Generate the chart from Compose** (kompose). Rejected: mechanical output, no probes, Secrets, hooks or StatefulSet semantics; we would hand-edit the result and lose the link anyway.
- **Y2. One neutral service description, generate both** (a YAML per service read by `sb`, emitting Compose files and chart templates). Strongest guarantee, but it rewrites the working Compose path first. Keep as a later step if drift keeps happening.
- **Y3. Hand-written chart in this repo plus a parity test in CI (recommended start).** Render Compose with a fixed sample `.env` and the chart with matching sample values, then compare per service: env variable names (and literal values where both are constant), image repository, container ports, probes. A new variable in a Compose file fails the test until the chart has it, or until it is listed in a small, commented allowlist of host-only variables (bind addresses, `COMPOSE_INSTANCE_NAME`). A `sb` Go test or `test/chart-parity.sh`; runs in rung 1.
- **Y4. Images carry their configuration (do alongside Y3).** Copy `postgresql.conf`, `pg_hba.conf` and `start-postgres.sh` into the `statbus-db` image (`init-db.sh` already is), so neither Compose nor the chart mounts copies. For Caddy, add a `kubernetes` rendering of the templates (TLS at the Ingress, same routes including `/monitor` and maintenance) that `sb config generate` writes into the chart's `files/` at build time, or that the proxy image renders from env at start. Either way one template set.

First concrete steps: (1) chart skeleton at `helm/statbus/` from P1-P8; (2) Y3 parity test against it; (3) Y4 for the db config files.

### 9b. Install: `sb` drives Kubernetes the way it drives a server

Today a server gets `setup.sh` (prepare Ubuntu) then `install.sh`/`./sb install` (questions, config, start, verify). On Kubernetes the cluster and GitOps tool are the site's own, so there is no setup script; the install step remains and should feel the same.

- **`sb k8s install`**: asks the same questions as `./sb install` (domain, slot, deployment mode, certificate, first admin), generates secrets, and writes a site folder: `values.yaml`, `secrets.sops.yaml` (encrypted to the site's age key), and the deploy object for the chosen tool: an Argo `Application`, a Flux `HelmRelease`, or nothing for plain Helm. With `--apply` it applies them (kubectl/helm with the current kubeconfig), waits for Healthy, runs the same functional health check as the server install, and prints the URL and first login. Without `--apply` it only writes files, for sites that commit them to their own Git repo. `--non-interactive` with an answers file, as today.
- **`sb k8s status`**: chart version, sync and health (from the Argo/Flux object), pods, `release_identity`, pending upgrade rows.
- **Graphical**: the Argo CD UI shows the application tree, sync, history and rollback; StatBus's own admin upgrades page shows versions and schedules upgrades (section 2). Flux has no UI; there `sb k8s status` is the view.
- **Our testing**: `ops/k8s-box.sh <argo|flux> install` calls `sb k8s install --apply --non-interactive` against the box, so the box exercises exactly what partners run, and the release-gate scenario (K3) reuses it.

**Q9.2** Is `sb k8s install` (writes a site folder, optionally applies) the right shape, and should it live in `sb` or in a separate script?

### 9c. The third entry point: installing with no local state

Today: `setup.sh` prepares a server, `install.sh` downloads `sb` on that server and runs `./sb install`. A cluster install starts from an operator's laptop or jump host with nothing StatBus-specific on it.

- **Entry: `install-k8s.sh`** (served like the others, `statbus.org/install-k8s.sh` and `/rc/`): downloads the `sb` binary for the operator's OS and architecture (release already builds six) to a temp dir and runs `sb k8s install`. Alternative for locked-down machines: `docker run -it -v ~/.kube:/root/.kube:ro ghcr.io/statisticsnorway/statbus-sb:<version> k8s install`.
- **Finding the cluster: the kubeconfig convention.** `KUBECONFIG` or `~/.kube/config`, current context, exactly as kubectl, helm, argocd and flux do; `--context` to choose another. That file already exists wherever someone can administer the cluster, so we invent nothing. `sb` prints the context name and API server and asks for confirmation before touching anything (`--yes` for scripts).
- **Where state lives afterwards: in the cluster, not on the laptop.** The namespace holds the site's settings (a `statbus-site` ConfigMap: answers, chart version, GitOps mode) and Secrets; the site repo (9d) holds the declarative files. A rerun of `sb k8s install` or `sb k8s status` from any machine with the kubeconfig reads them back, so there is no laptop state to lose. The one thing printed and saved locally on first install is the age private key backup (and stored in the cluster as a Secret for the decrypting operator).
- **Detecting the GitOps tool:** look for Argo CD (`applications.argoproj.io` CRD) or Flux (`helmreleases.helm.toolkit.fluxcd.io`); if neither, offer plain Helm or to install the in-cluster repo setup of 9d.

**Q9.3** Entry via `install-k8s.sh` plus kubeconfig convention, with state kept in the cluster?

### 9d. In-cluster Git as the site's source of truth (avoids GitHub/GitLab integration)

Idea: run a small Git server inside the cluster that holds the site's configuration repo. Argo CD or Flux watch it; the StatBus upgrader commits version bumps to it with a credential that never leaves the cluster; operators clone it, review history, and push changes; a push mirror copies it to GitHub, GitLab or any remote the site likes, for backup and audit.

This makes option U2 (git write-back) cheap: one integration (our own Git server), not one per provider, and no external write credentials.

Candidates (all Go, single binary): **Gitea** (web UI, users, push mirrors, webhooks to Argo/Flux for instant sync, Helm chart available; Forgejo is its community fork with the same features), **Soft Serve** (SSH-only, very lean, no web UI), or a bare git-http container (leanest, no UI, no mirrors).

Flow on upgrade: UI schedules, the upgrader takes the backup and read-only window, commits `version: X` to the in-cluster repo, Argo/Flux sync (webhook, no polling delay), the upgrader watches health, completes or reverts the commit and restores.

Costs and loops to design:
- Bootstrap: `sb k8s install` installs the Git server first (plain Helm or a separate Argo Application from our chart repo, not from the repo it serves), seeds the site repo, then creates the StatBus Application pointing at it.
- Its data needs backup; the push mirror covers the repo content, the PVC covers users and settings.
- If it is down, Argo/Flux stop syncing but running pods continue; upgrades wait.
- One more component to upgrade: pinned in our chart release, upgraded with StatBus.
- Sites that insist on their own Git: the repo URL becomes a setting; the upgrader then needs a write credential there (U2 as before) or falls back to U8 (manual bump).

**Q9.4** In-cluster Gitea (or Forgejo) as the default site repo, with external repos as an option?

### 9e. What the upgrader really needs from Git: a repo and an SSH deploy key

Revised after discussion: the essential requirement is a Git repository and an SSH deploy key with write access. Every provider (GitHub, GitLab, Gitea/Forgejo, Bitbucket, a bare `git` over SSH) supports write-enabled deploy keys, and plain Git over SSH needs no provider API. The provider-integration cost only appears with pull requests and webhooks, which we do not need:

- Argo CD or Flux get the repo URL and a read key (one Kubernetes Secret). Default polling is about three minutes; after a push the upgrader asks for an immediate refresh (Argo: annotate the Application with `argocd.argoproj.io/refresh`; Flux: annotate the `GitRepository` with `reconcile.fluxcd.io/requestedAt`), which needs `patch` on that one object only.
- **Verification by doing.** `sb k8s install` pushes the first commit with the write key (proves write access), then waits until Argo/Flux reports that exact commit synced and healthy (proves read access, credentials and wiring end to end). The upgrader repeats the same check on every upgrade, so a revoked key or a broken hook shows up as a named failure, not a silent stall.
- **Default:** the site's existing Git with a deploy key. **Fallback:** in-cluster Gitea/Forgejo (9d) for sites with no Git server. **Leanest fallback:** Soft Serve, a single Go binary in one pod with a volume, reached only over SSH (repos and users managed with `ssh <host> repo create ...`); no web UI and no built-in push mirror.

## 9f. Exposure: domain, ingress and ports as chart values

The partner chart already had the right shape: `siteUrl` is the one public address (domain derived from it), and an `ingress:` block with `enabled`, `className`, `host` (defaults to the host of `siteUrl`), `annotations` and `tls.enabled`/`tls.secretName`, routing everything to the in-cluster Caddy proxy on port 80. No node ports are opened; the cluster's ingress controller owns 80/443. We keep that shape and add:
- `exposure.type: ingress | gateway | none`: classic Ingress, Gateway API `HTTPRoute` (with `gateway.parentRef`), or nothing (site brings its own route to the `proxy` Service).
- `ingress.annotations` stays free-form because each platform needs different ones (for example EKS ALB `alb.ingress.kubernetes.io/*`, GKE `kubernetes.io/ingress.class: gce`, cert-manager `cert-manager.io/cluster-issuer`).
- TLS: an existing Secret, or cert-manager via annotation; Caddy inside stays HTTP-only.
- Public Postgres access (the standalone 5432 TLS/SNI route) as an optional `database.public` block producing a `LoadBalancer` Service or a Gateway `TLSRoute`; off by default.

## 9g. Platform matrix: what we build must run on private clusters and the big clouds

| Platform | Managed control plane | GitOps it offers | Constraints that matter for the chart |
|---|---|---|---|
| k3s / RKE2 / kubeadm on own servers (our boxes, Hetzner) | no (Hetzner sells no managed Kubernetes; CSI driver and cloud controller available) | Argo or Flux installed by the site | local-path storage has no snapshots; ingress is Traefik (k3s) or the site's choice |
| AWS EKS | yes | Argo CD as an EKS managed capability, running in the AWS control plane | sign-in through IAM Identity Center, no local Argo users; custom Lua health scripts may behave differently; ALB ingress annotations; EBS CSI for snapshots |
| Azure AKS | yes | Flux (GitOps extension) | Azure Disk CSI snapshots; App Gateway or NGINX-based ingress |
| Google GKE | yes | Config Sync | Autopilot: no privileged pods, resource requests required, restricted capabilities |
| Red Hat OpenShift | yes (or self-run) | OpenShift GitOps (Argo CD) | restricted SCC: random non-root UID, no root, no fixed UIDs |
| Linode / Akamai LKE | yes, standard control plane free; HA control plane $60/month; nodes are ordinary Linodes; NodeBalancer $10/month | none built in | Linode block storage CSI; cheapest real managed cluster for a gate run |

Cross-platform requirements this table implies (each becomes a chart principle):
1. **Non-root, restricted pods** (biggest risk): every container runs as non-root with no added capabilities, read-only root filesystem where possible, writable paths as `emptyDir`. Our `statbus-db` (Postgres entrypoint), `statbus-proxy` (Caddy) and `statbus-app` images must be checked and adjusted.
2. **Resource requests on every container** (GKE Autopilot rejects or defaults pods without them).
3. **Exposure is a value** (9f), never hard-coded.
4. **Backup falls back to `pg_dump`** when the storage class has no snapshot support.
5. **Database always in-cluster**: managed Postgres (RDS, Cloud SQL, Azure Database) cannot load our extensions (sql_saga, pg_graphql and others), so external managed Postgres is out of scope; state this in the install guide.
6. **multi-arch images** (amd64 and arm64) for Graviton and Ampere nodes; confirm all five images are published for both.
7. **No cluster-scoped objects in the chart** (CRDs, ClusterRoles), so it installs into one namespace with namespace-admin rights, which is how most enterprise platform teams hand out access.

### Testing these without the vendors

Most vendor constraints can be reproduced on our own k3s boxes, so `sb` support and the chart are tested before any cloud bill:
- **Pod Security Admission `restricted`** on the StatBus namespace (`pod-security.kubernetes.io/enforce: restricted`) reproduces the OpenShift and Autopilot non-root rules. Deferred with the non-root work (see 9h note); switch it on in `ops/k8s-box.sh` when that branch lands.
- **A ValidatingAdmissionPolicy requiring resource requests** reproduces Autopilot's request rule.
- **Namespace-only RBAC**: run `sb k8s install` with a kubeconfig whose user is admin of the namespace only, as an enterprise platform team would grant.
- **Ingress variants**: Traefik (k3s default) and Gateway API (Envoy Gateway) on the box; `exposure.type: none` with a hand-written route.
- **Storage without snapshots**: k3s local-path proves the `pg_dump` fallback; Longhorn on the box proves the snapshot path.
- **arm64**: a Hetzner CAX (Ampere) box runs the same script.
- **OpenShift itself**: OKD or MicroShift on a box, later, once restricted PSA passes.
- **One real managed cloud before calling it supported**: Linode LKE is the cheapest (free control plane, pay only for nodes); EKS with managed Argo CD is the most demanding Argo case.

**Q9.5** Which managed cloud gets the first real run: LKE (cheap, plain managed Kubernetes) or EKS (managed Argo CD)? Proposed order: k3s+Argo box, then LKE, then EKS only when a partner needs AWS.

**Deferred (owner, 2026-12-01):** non-root / restricted pods. It changes the images and the Docker Compose setup as well, so it runs as its own branch with its own agent after the questions here are settled. Until then the dev boxes do not enforce PSA `restricted`.

### 9h. The partner stack (answers from the partner's IT admin, 2026-12-01)

General facts we test and support against; site-identifying details stay out of this public sheet.

| Topic | Partner stack | Consequence for us |
|---|---|---|
| Distribution | k3s 1.37 | Same as our Argo box; our tests are representative. |
| Outside traffic | the cluster's ingress (Traefik), no separate load balancer | Traefik holds 80/443, so Caddy cannot take them through k3s ServiceLB (L10). Decided: option A, TLS passthrough (9i). |
| Storage | local-path for test, Ceph for production; ext4 | Snapshot support depends on their Ceph setup (not stated); the rsync/pg_dump backup (L5, L8) must work without snapshots. |
| Certificates | files (an official wildcard certificate) | Caddy takes the certificate files as on a server; the key lives SOPS-encrypted in the StatBus repo (9i). |
| Argo CD | 3.3, installed by Helm, watching the site's own GitLab | Repository layout (one repo for the cluster or one per app) and write access for a StatBus-only repo still to settle (D4). |
| Secrets | plain Kubernetes Secrets today | SOPS+age is new for them; prototype `sb` doing the decryption so no extra operator is needed (9i). |
| Access | namespace only, no Pod Security level enforced | The chart creates nothing cluster-scoped; the upgrader cannot patch its Argo Application in the argocd namespace without one grant from the admin, or Argo's applications-in-any-namespace (to settle in D5). |
| Registry | their own Harbor | Already covered by the registry setting (L9). |
| Backups | none today | Our backup volume and pg_dump (L5) are their only backup at first. |
| Architecture | amd64 only | Already covered. |

### 9i. Exposure and certificates on the partner stack (decided 2026-12-01)

- **Option A: Traefik passes encrypted traffic through to Caddy.** Traefik routes 443 by server name (SNI) without decrypting (`IngressRouteTCP` with `tls.passthrough`), and a Traefik entry point on 5432 passes PostgreSQL TLS through the same way. Caddy keeps TLS and its TLS+SNI database route (L4), so pgAdmin and DBeaver connect with `sslnegotiation=direct` (PostgreSQL 17+ clients) as on a server. The site adds the 5432 entry point to Traefik once.
- **Certificate:** given to `sb` as PFX or PEM plus key (same code as `./sb install`), stored as a Secret Caddy mounts; the generated Caddyfile points at it as on a server. Renewal is one `sb` command that re-encrypts, commits, and Argo applies.
- **Secrets in Git:** the certificate key, database passwords and JWT secret live SOPS-encrypted with age in the StatBus repo. Open: decryption by an in-cluster operator or by `sb` itself; prototype `sb` first, because it is the tool we control.

### Former questions for the partner's IT admin (answered above)

0. Load balancing: how do outside users reach services (MetalLB, kube-vip, ingress on host ports, an external load balancer in front)?
1. Which Kubernetes distribution and how installed: kubeadm, k3s, RKE2, MicroK8s (snap), Charmed Kubernetes, or other? Output of `kubectl version` and `kubectl get nodes -o wide`.
2. Storage: `kubectl get storageclass` and `kubectl get volumesnapshotclass`. What backs the default class (local disk, NFS, Longhorn, Ceph/Rook, OpenEBS, a SAN)? Is the filesystem under it ext4, XFS, Btrfs or ZFS?
3. Ingress and TLS: which ingress controller (`kubectl get ingressclass`), and where certificates come from (cert-manager, an internal CA, files).
4. Argo CD: version, installed how (manifests, Helm chart, operator), and does Argo watch a Git repo they host? Which provider (GitHub, GitLab, Gitea, other), and can it accept an SSH deploy key with write access?
5. Secrets: do they run Sealed Secrets, External Secrets, SOPS or a vault today?
6. Access: does the StatBus operator get cluster-admin or only a namespace? Any Pod Security level enforced?
7. Registry: do they mirror our ghcr images into their registry by policy (no direct internet from the cluster)? Then the chart's single registry setting and our release must list every image to mirror.
8. Backups: what do they back up today (etcd, volumes), and where to?
9. Node architecture: all amd64, or any arm64?

- One guide: prepare Ubuntu LTS, install k3s, install Argo CD, create namespace and Secret, create Application from a template, first login.
- `sb` could print the Application and Secret manifests from interactive answers (reusing the install questions).
- **Q9.1** Do we support the partner's current deployment through migration to the official chart (data in their PVC kept)?

## 10. Research backlog

| # | Item | Owner | Status |
|---|---|---|---|
| R1 | Prototype U1: ServiceAccount with `resourceNames`-scoped patch on an Application; confirm self-heal interaction and `ignoreDifferences` | agent | todo |
| R2 | Prototype migrate as PreSync vs Sync-wave Job on first install (PreSync runs before the db exists on first sync) | agent | todo |
| R3 | Reproduce why PostgREST missed the existing post-migrate NOTIFY on a first install | agent | todo |
| R4 | Key-by-key config map (Q5.1) | agent | todo |
| R5 | Argo CD resource actions (Lua) and proxy extensions feasibility for a "Upgrade StatBus" button | agent | todo |
| R6 | CNPG with `statbus-db` image: extensions, init scripts, roles | agent | todo |
| R7 | VolumeSnapshot support on k3s local-path (none) vs Longhorn/OpenEBS; decides B1 feasibility | agent | todo |

## References

- Argo CD Helm: https://argo-cd.readthedocs.io/en/stable/user-guide/helm/
- Argo CD sync phases and waves: https://argo-cd.readthedocs.io/en/stable/user-guide/sync-waves/
- Argo CD resource hooks: https://argo-cd.readthedocs.io/en/stable/user-guide/resource_hooks/
- Argo CD RBAC: https://argo-cd.readthedocs.io/en/stable/operator-manual/rbac/
- Argo CD resource actions: https://argo-cd.readthedocs.io/en/stable/operator-manual/resource_actions/
- Argo CD UI and proxy extensions: https://argo-cd.readthedocs.io/en/stable/developer-guide/extensions/proxy-extensions/
- Argo CD Notifications: https://argo-cd.readthedocs.io/en/stable/operator-manual/notifications/
- Argo CD Image Updater: https://argocd-image-updater.readthedocs.io/en/stable/
- Helm OCI registries: https://helm.sh/docs/topics/registries/
- CloudNativePG backups: https://cloudnative-pg.io/docs/devel/backup/
- PostgREST schema cache reload: https://docs.postgrest.org/en/stable/references/schema_cache.html
- Internal: [upgrade timeline](../upgrade-timeline.md), [recovery model](../upgrade-recovery-model.md), [release ladder](../release-ladder.md), [monitoring](../monitoring.md), [deployment](../DEPLOYMENT.md), [install/upgrade testing](../install-upgrade-testing.md)
