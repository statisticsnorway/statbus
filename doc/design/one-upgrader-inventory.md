# One upgrader: runtime inventory of `sb upgrade service` (ticket c1b7dx, step 1)

Status: approved 2026-12-02 17:18 (see The interface). No code changes yet.

**Handover superseded (2026-12-04):** `Runtime.Handover` and the handover
commit that replaced the upgrader pod are gone. On Kubernetes the upgrader
runs in a checkout on the `statbus-upgrader` pod's home volume and hands
over as on a server (`Runtime.ProcureSb`, the supervisor restarts the
unit); see [k8s-host-pod.md](k8s-host-pod.md).

Goal (owner, 2026-12-02 15:46): one unified upgrade code path for servers and
Kubernetes; nothing ships until it is sound and every gate passes.

Method: every place in `cli/internal/upgrade` (non-test code, branch
feat/k8s-prototype at 906331b2) that touches Docker, Compose, systemd, the
host's disk outside the project, or the binary, grouped by the function that
does it. Counted from the source; each group is one future commit in step 2.

## The four jobs

| Job | Meaning | Server (Docker implementation) | Kubernetes (Git implementation) |
|---|---|---|---|
| **Apply** | make a desired state true: which services run, at which version | `docker compose up/stop/start`, `pull` | commit `running:` and `commitShort` to the site repository, push, refresh, wait applied |
| **Observe** | report the real state: which services run, at which image, healthy or not, logs | `docker compose ps`, `docker inspect`, `docker compose logs` | pods and their images and readiness; GitOps status; pod logs |
| **Handover** | hand the rest of the upgrade to the new version's upgrader | swap `./sb`, `exit 42`, systemd restarts it | handover commit replaces the upgrader pod; the new pod resumes |
| **Maintenance** | turn the maintenance page on or off | file `$HOME/statbus-maintenance/active` | key `active` in ConfigMap `statbus-maintenance` |

Not runtime jobs (shared as they are): the database work (read-only window,
`public.upgrade` rows, migrations through `internal/migrate`), the progress
marker (`tmp/upgrade-in-progress.json`), Git operations on the StatBus
checkout, release and manifest resolution, and the snapshot copy itself once
its source and destination are mounted paths.

## Inventory by function

### Apply (14 sites)

| File: function | What it does today |
|---|---|
| service.go: executeUpgrade (5) | stop app, worker, rest; stop db; the handover's surroundings |
| service.go: applyNewSbUpgrading (3) | pull new images; start db; start services (post-handover steps 8, 9, 12) |
| exec.go: pullImagesForCommitShort | `docker compose pull` for a version |
| exec.go: startDatabaseAndItsProxy (2) | `docker compose start db`, `docker start <proxy>` |
| exec.go: EnsureDBUp | `compose up db` |
| service.go: rollback (2) | stop the client services, verify stopped |
| service.go: stopAndVerifyRecoveryClients (2) | stop and verify (recovery path) |
| service.go: ReattemptRestore (2) | stop and verify before a second restore |
| service.go: abortFailedPreBackupStop | stop path when the pre-backup stop fails |
| service.go: startSourceApplicationStack | start the old version's services after rollback |
| service.go: convergeSourceDatabaseContainer | recreate db at the source version |
| service.go: convergeParkedServingTierToCurrentTree | recreate services for a parked box |
| service.go: completeInProgressUpgrade | `compose up` in the flagless heal |

All of these reduce to: `Apply(desired)` where desired = version + set of
running services, plus `WaitApplied`. Stop-and-verify (`compose.VerifyStopped`)
is Apply(off) + Observe until off.

### Observe (17 sites)

| File: function | What it reads |
|---|---|
| containers.go: containersAtFlagTarget (4) | `compose ps`: are the containers at the marker's target version |
| service.go: sourceServingContainerEntries | `compose ps -a`: which serving containers exist |
| service.go: dockerContainerImageID, dockerContainerConfigImage, dockerImageReferenceID | `docker inspect`: which image a container runs |
| service.go: sourceServingRenderedImageReferences | `compose config`: which images the source version would run |
| exec.go: proxyContainerID, proxyContainerMissing | does the proxy container exist |
| exec.go: verifyRecoveryClientsStopped | are the clients stopped |
| migrate_oom_probe.go: inspectDBContainerState (2), dbLogTail | was the db killed for memory; its last log lines |
| service.go: captureContainerLogs | logs for the failure record |
| bundle.go: WriteBundleSections (2), bundleJournalctlBody (2) | support bundle: `compose ps`, logs, journal |

These reduce to: `Observe() -> []ServiceState{name, running, image, healthy}`,
`Logs(service, n)`, and `KilledForMemory(service)`. The support bundle uses
the same three.

### Handover (3 sites)

| File: function | What it does |
|---|---|
| service.go: executeUpgrade | `replaceBinaryOnDisk`, marker to `new-sb-swapped`, `os.Exit(42)` |
| service.go: selfUpdate | the same handoff outside an upgrade |
| service.go: replaceBinaryOnDisk | fetches and swaps the binary |

Reduces to: `Handover(version)`: after it returns, this process stops and the
target version's upgrader resumes from the marker.

### Maintenance (1 site)

| File: function | What it does |
|---|---|
| exec.go: setMaintenance | writes or removes `$HOME/statbus-maintenance/active` |

### Server-only, stays outside the interface (3 sites)

| File: function | Why it stays |
|---|---|
| service.go: systemctl wrapper (line 419), handoffToRenamedUpgraderUnit, the dispatch `reset-failed` | the systemd unit's own lifecycle; on Kubernetes the Deployment plays that role |
| watchdog.go | systemd watchdog pings; a Kubernetes liveness probe is the counterpart |
| exec.go: backupDatabase, restoreDatabase (`docker run alpine rsync`) | not a job of its own: the copy becomes `upgrade.PrepareSnapshotDir` + rsync on mounted paths on both runtimes (the k8s upgrader already does this); on a server the data volume is mounted into the host process's view through a helper container, which is the only server-specific part |

## Kubernetes-only, stays outside the interface

| Piece | Why it stays |
|---|---|
| `sb k8s seal` / `apply` | install time: the site repository's sealed Secrets |
| `sb k8s grants`, the Argo CD sync timeout check | install time: the GitOps grant or the file for the admin; tells the operator what is missing, since the upgrader has no channel to the cluster's operator |
| db placement (the db follows the upgrader pod) | the chart's counterpart of one host |
| liveness probe on the upgrader pod | the counterpart of the systemd watchdog |

Inside the Git implementation, invisible to the upgrader: refresh after each
push, ending a stuck Argo CD sync, replacing a db pod stuck on a broken image,
rebasing on a person's push to the site repository.

The pattern: each runtime keeps its install-time setup and its supervision of
the upgrader (systemd unit or Deployment); everything during an upgrade goes
through the one interface.

## The interface

`Handover` (owner, 2026-12-02 17:18; used systematically in code, docs and
diagrams) names what both runtimes do: hand the rest of the upgrade to the
target version's upgrader. It replaces the earlier word "pivot".

Status: approved by the owner 2026-12-02 17:18 without modification apart
from that name.

```go
type Runtime interface {
    Apply(ctx, Desired) error              // version + running set; returns when applied or fails
    Observe(ctx) ([]ServiceState, error)   // what runs, at which image, healthy
    Logs(ctx, service string, lines int) (string, error)
    KilledForMemory(ctx, service string) (bool, error)
    Handover(ctx, version string) error       // does not return on success
    SetMaintenance(on bool, note string) error
    DataPaths() (pgdata, snapshots string) // where the snapshot copy reads and writes
}
```

## Step 2 order (servers only, behaviour identical, one commit each)

1. Maintenance (1 site): smallest, proves the pattern.
2. Observe (17 sites): read-only, cannot change behaviour if outputs match; table tests compare old and new outputs.
3. Apply, stop-and-verify group (rollback, recovery, restore paths).
4. Apply, start and pull group.
5. Handover.
6. Snapshot copy through DataPaths.

Each commit: `go test ./...` green, then the install-recovery scenarios and
release ladder gates for that release.

## Open for step 3

Docker-only reads that stay outside `Runtime` after step 2 group 2b. Each
decides or reports which image a container really runs; the Git
implementation decides what "at target" means, and `ServiceState` grows an
image-identity field then. Each carries the comment "Docker-only, step 3".

| File: function | What it reads |
|---|---|
| service.go: dockerImageReferenceID | `docker image inspect --format {{.Id}}`: the image ID a reference names |
| service.go: sourceServingRenderedImageReferences | `docker compose config`: the images the source version would run |
| exec.go: proxyContainerID | `docker compose ps -a -q proxy`: Kubernetes runs the proxy too (a Caddy Deployment), but starting an existing container by its ID is a Docker mechanism |
| bundle.go: WriteBundleSections, bundleJournalctlBody | support bundle: `compose ps`, logs (`--no-color --tail`, a different argument order from Logs), journal |

`KilledForMemory` returns the container's last exit state (OOMKilled, exit
code, start time), not a bare bool: the migration OOM classifier tells an
OS memory kill from a plain SIGKILL exit (137) and a restart during the
migration. Kubernetes reports the same facts in the pod's
`lastState.terminated` (reason `OOMKilled`, `exitCode` 137, `startedAt`).

## Step 2 as built

Server calls now go through `Runtime` (cli/internal/upgrade/runtime.go), one
group per commit on feat/k8s-prototype: Maintenance, Logs + KilledForMemory,
Observe, Apply (stop-and-verify, pulls and db starts, serving starts),
Handover, DataPaths. Deviations from the approved signatures, each agreed in
review:

- `KilledForMemory` returns the exit state (see above).
- `Apply(ctx, Desired)`: Desired's top level is Stop, VerifyStoppedWithin,
  Pull, Start, Recreate, Timeout; the server runner details sit in
  `Desired.Docker`, kept byte-identical in step 2 for step 3 to collapse.
- `Handover(ctx, HandoverPlan) error`: the plan carries a `Commit` callback
  for the upgrader's own work between staging the target and moving control
  (C5 kill site, post-swap marker, progress close); a failure names its stage
  (procure, commit, transfer) so the upgrader keeps its rollback decisions.
- `DataPaths()`: on a server pgdata is the database's Docker volume name,
  mounted into the copy's helper container (`docker run alpine rsync`).

`selfUpdate` (service.go) had no callers and was deleted.

Closed in step 3 (S3.1): container image identity is
`ServiceState.RequestedImage` and `ServiceState.DaemonImageID`, lazy reads
the runtime runs only when called (so callers keep their order and error
texts); `containersAtFlagTarget` and the serving-era checks read them;
database health is `Observe(ObserveQuery{HealthOf: "db"})` (Docker keeps
`compose exec db pg_isready`). `ExpectedImages` (what a version would run)
is added when the Git implementation needs it.

Closed in step 3 (recovery of a displaced park in the pod):
`Runtime.RenderedServingImages` (Docker: `docker compose config`, same
errors; Kubernetes: the serving Deployments' pod templates) and
`Runtime.ImageReferenceID` (Docker: `docker image inspect`, unchanged;
Kubernetes: the registry). On Kubernetes an image's identity is its config
digest, as Docker's image ID: a node keeps one image under every repository
digest it was pulled by and the kubelet reports any one of them, so
`Observe` resolves the reported digest to the config digest, and
`ImageReferenceID` resolves a reference through its index to the nodes'
architecture. Each costs a registry lookup (the configured registry, with the
site's pull secret, through the egress proxy; a pod's digest is resolved once
and cached), and an unreachable registry is a clear error: the identity is
unknown, never guessed.

Also closed in step 3: the upgrade backup and the rollback restore copy the
database through `Runtime.SnapshotData` and `Runtime.RestoreData` (Docker:
the alpine helper container, unchanged; Kubernetes: rsync of pgdata/ in the
upgrader pod), and recovery guidance names `Runtime.InspectServicesCommand`
(Docker: `docker compose ps -a`; Kubernetes: `kubectl -n <ns> get
deployments,statefulsets,pods`).

Also closed in step 3: the post-restart health check reaches PostgREST
through the Runtime. `PostgRESTHealthURL` is the auth_status probe and
`ProbePostgRESTReady` the schema-cache warmup (Docker: REST_BIND_ADDRESS
and the loopback admin REST_ADMIN_BIND_ADDRESS from .env, unchanged;
Kubernetes: the rest Service, and the rest pod's readiness, whose probe
GETs admin /ready, with the Service routing to it). A service's health on
Kubernetes is its pod Ready and not terminating, a ready endpoint of its
Service, and the Service accepting a connection.

## Risks seen in the inventory

- **Observe is where recovery decides direction.** Its outputs drive forward-or-rollback. A Git implementation must report "at target" only when the pods really run the target images, never from Git alone.
- **Stop-and-verify on Kubernetes** means replicas 0 and then waiting until the pods are gone, not merely that the commit was applied.
- **`docker compose exec db pg_isready`** becomes a SQL connection probe, which works on both runtimes and could replace the Docker form for both.
- **The support bundle** depends on journalctl; on Kubernetes it would collect pod logs.

## Open for the owner

1. Is the interface above (Apply, Observe, Logs, KilledForMemory, Handover, SetMaintenance, DataPaths) the right cut?
2. Is the step-2 order acceptable, starting with Maintenance?

## Step 3, S3.4 plan: the upgrader pod runs `sb upgrade service`

`Service.Run` and the upgrade path call the host directly besides the
runtime. Each becomes a method of a second interface, `Host`, with a server
implementation that keeps today's calls byte-identical (as `Runtime` did in
step 2) and a pod implementation:

| Server step | Pod |
|---|---|
| systemd notify (READY, WATCHDOG), unit floor announce/stamp | no-op; the pod's probes and restart policy |
| install-holder boot wait (`sb install` owns the box) | the same flag file on the data volume (statbus-tmp/) |
| operator credentials, `./sb config generate`, MigrateSecrets | none: the chart sets the environment |
| StatBus clone at the project dir: discovery, signatures, commit metadata, migrations tree | a StatBus clone on the data volume, the same git calls (discovery and signature checks stay identical) |
| tree checkout to target (recovery boot), `pre-upgrade` branch, restoreGitState | none: the target's tree is its image; the handover commit moves it |
| binary procurement (`docker cp` from statbus-sb, self-verify) | none: the target's upgrader image carries its sb |

The upgrade states, the marker (holder "service"), the rollback decisions and
the database work stay one code path. S3.4 commits: (a) `Host` with the
server implementation, no behaviour change, parity tests; (b) the pod
implementation and the clone on the volume; (c) the chart runs
`sb upgrade service` (with guppy, who owns the chart) and
`upgrader-serve` goes.
