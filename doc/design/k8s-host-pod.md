# The upgrader pod as a small host

Status: decided by the owner on 2026-12-04 (host pod; the UpgraderManager
interface, below). Being built under 0wf7wx.
Related: [one-upgrader inventory](one-upgrader-inventory.md),
[registry-only release source](registry-only-release.md) (level 2, 4adjhc),
[Kubernetes with Helm and Argo](kubernetes-helm-argo.md).

## Decision asked

On Kubernetes, the upgrader pod stops being "the target version's image" and
becomes a miniature of the server host: a small, stable image (`statbus-upgrader`) with a
volume that holds a checkout of the site's version, exactly as `~/statbus` does
on a server. The supervisor runs `sb upgrade service` the way systemd does, and
an operator runs `./sb ...` in the pod the way they would over ssh.

## Why

The branch today puts the version's files into images: the db image carries
`sb`, `migrations/`, `dbseed/`, the Helm chart, rsync and openssh, because a
pod has no checkout. That one choice causes most of the remaining differences
between the two installations:

- The db image differs between server and Kubernetes, so servers are not
  byte-identical, and master's image workflow cannot build the branch (the
  server recovery arcs could not run at 3c6a07122, run 47206839999).
- The pod upgrader runs a frozen version, so a version change is "the next
  image takes over" rather than "check out, fetch its sb, hand over". The two
  Kubernetes-only handover defects of 2026-12-03 (c998a0709, 4577fafda) came
  from that difference.
- The upgrader is PID 1, so `sb install` in the pod cannot stop it before a
  repair the way it stops the systemd unit on a server (the open S3.7
  question).

## The model

One pod, still called the upgrader, standing in for the server host.

| Server host | Upgrader pod |
|---|---|
| Ubuntu with systemd | the `statbus-upgrader` image, its supervisor as PID 1 |
| `statbus-upgrader@statbus.service` runs `./sb upgrade service` | the supervisor runs `./sb upgrade service` as its child |
| `~/statbus`, a git checkout of the site's version | a volume mounted at the same path, holding the same checkout |
| `./sb` downloaded from `statbus-sb:<commit>` | the same |
| `systemctl stop/start` the unit | the supervisor's control command, same verbs |
| an operator over ssh runs `./sb install` | an operator over `kubectl exec` runs `./sb install` |
| Docker Compose applies the services | Git plus Argo or Flux applies them (Runtime) |
| the maintenance file | the ConfigMap key (Runtime) |

`sb install` stops the upgrader through the UpgraderManager interface before it repairs:
systemd on a server, the supervisor in the pod. That is the same hard stop on
both, so the "cooperative pause" and "separate repair job" options fall away.

### One pod or two

Two pods (a manager that controls a separate upgrader pod) would need the
manager to stop and start the upgrader through the Kubernetes API (scale to
zero), which a GitOps tool may revert, and which brings back a Kubernetes-only
control path. One pod with a supervisor keeps the parent-child relationship a
server has, so the upgrade code sees the same thing on both. Recommendation:
one pod.

### The supervisor

It must be small and change rarely, because it is the one piece not upgraded
by the checkout (as systemd is not upgraded by StatBus). Two candidates:

- A tiny Go program in this repository, in the `statbus-upgrader` image,
  released with StatBus but expected to change rarely. It runs the child,
  restarts it on exit, forwards SIGTERM, and offers `stop`, `start`, `status`
  on a local socket. `sb` calls it through UpgraderManager (below).
- An off-the-shelf supervisor (s6-overlay). Mature, but its control verbs and
  restart semantics are another thing to map.

Recommendation: the small Go program, because its semantics can mirror what
the upgrader relies on from systemd (restart policy, stop timeout, notify) and
nothing more.

### What the image carries

The `statbus-upgrader` image: the supervisor, git, rsync, ca-certificates, a shell.
No StatBus version content. The checkout volume holds the version; `sb` comes
from `statbus-sb:<commit>` as on a server.

### Names

`statbus-upgrader` names the workload, its container and its image, matching
the server's `statbus-upgrader@statbus.service`. On both, the name is the place
the upgrader runs, not the upgrader's code: the unit file and the image are
the stable frame, and the `./sb` they run comes from the checked-out version.
The image is built with every StatBus commit and released with every release,
like the other images, but the site values name it by digest
(`upgraderDigest`): the upgrade's last finishing step moves the pod to its
release's frame, which restarts the pod only when the digest changed. The
build is reproducible, so a release whose frame and OS packages did not
change has the previous digest and leaves the pod running; OS patches reach
the frame with the next release (owner decision 2026-12-17, task 0edbym).
The frame has no version or cadence of its own, and runs only with the
release it came with.

### How sb talks to the supervisor (owner decision 2026-12-04)

`sb` manages the upgrader through one interface, UpgraderManager, with two
implementations: systemd on a server (the systemctl, journalctl and loginctl
calls sb makes today) and the pod's supervisor (its own verbs on its local
control socket). Both sit in the same place, the upgrader's own host, so the
pod needs no SSH and no second pod.

The supervisor does not pretend to be systemd. A program answering as
systemctl while it is not systemd would surprise whoever runs it in the
pod (principle of least surprise), so the pod has no systemctl, journalctl
or loginctl; an operator uses `./sb upgrader status|start|stop|logs`, as
on a server. The interface's methods name what sb needs (install the
unit, stop and wait, quiesce before a repair, start, state, logs), not
systemd's verbs. Rejected: imitating systemd's commands in the pod (option
A), and real systemd in the pod (privileged, refused by restricted
clusters).

## What becomes identical

| Today on the branch | With the host pod |
|---|---|
| db image carries sb, migrations, seed data, chart, rsync, ssh | one plain db image for both |
| Kubernetes reads migrations and seed data from the image | both read them from the checkout |
| version change: the next image takes over | both: check out, fetch its sb, hand over |
| rollback returns to an old image | both check out the previous commit |
| `sb install` cannot stop the upgrader | both stop it first (systemd, supervisor) |
| version trust: image digests on Kubernetes, git signature on a server | both: the git commit signature |
| image workflow differs from master's | master's workflow builds everything (plus the optional egress image) |

## What legitimately stays different

These four are what Runtime and UpgraderManager abstract:

- applying services: Docker Compose, or a Git push read by Argo or Flux;
- the supervisor: systemd, or the pod's supervisor;
- the maintenance switch: a file, or a ConfigMap key;
- where data lives: host directories and Docker volumes, or Kubernetes
  volumes.

## Level 2 air gap (4adjhc)

A git checkout makes GitHub the release source again, which level 2 (registry
only) excludes. To keep the model ready for it: publish each commit's source
tree as a signed source image (`statbus-source:<commit>`) next to the service
images. Where the site has no git access, the `statbus-upgrader` image extracts that
image into the checkout volume instead of `git checkout`; the volume holds the
same files either way, and the signature check moves to the image signature.
A standalone server can use the same path offline. This is not needed for
level 1 and can be built with 4adjhc.

## Placement and storage

The upgrader copies pgdata for snapshots, so it mounts the database's volume.
With ReadWriteOnce storage the upgrader and the database must run on the same
node; ReadWriteOncePod storage would refuse the second pod. This is unchanged
from the branch today. The checkout volume is new and small (the repository
plus `sb`), ReadWriteOnce, owned by the upgrader pod alone.

## Cost

- Rework of the pod model on the branch: the `statbus-upgrader` image and its supervisor,
  the checkout volume in the chart, UpgraderManager (stop, start, notify),
  and removal of the version content from the db image.
- The upgrade logic proven on 2026-12-03 stays; its Kubernetes-only handover
  path shrinks to the server's.
- Every Kubernetes gate is re-walked by hand, then the 12-gate counted run,
  the UI gate and the level 1 air-gap gates are re-run. The server ladder,
  arcs included, can then run on the branch unchanged.

## Order of work, after approval

1. Supervisor program and image, with its stop/start/status verbs and a unit
   test of restart and stop semantics.
2. UpgraderManager: `sb install` stops and starts the upgrader through it.
3. Chart: the upgrader pod gets the `statbus-upgrader` image and the checkout volume;
   the db image loses the version content.
4. First install in the pod: clone, verify the signature, fetch `sb`, run
   `./sb install` (replaces the bridge first-install step).
5. Delete what the replaced model needed, in the same series (below).
6. Walk each gate by hand on one box, then the counted runs.
7. One installer and platform selection (0c9xx0, below), then the server
   ladder at the frozen tip.

Steps 1 to 5 are built on the branch (2026-12-04): `cli/internal/supervisor` and
`cli/statbus-upgrader` (first start in `firststart.go`),
`cli/internal/upgradermanager`, the chart's `statbus-upgrader`
Deployment with PVC `upgrader-home`, the db pod reading its server files
from the checkout as Compose mounts them, and `statbus-upgrader` in the
Images workflow. The checkout volume is also where the upgrade marker
lives (`~/statbus/tmp`), as on a server.

Step 6 started on an argo box (2026-12-04/05). The first start installed
a site from nothing (clone, `sb` fetch and `./sb install` in about a
minute, the site answering). Two defects showed and are fixed: the
provided certificate was not in the checkout, so the unit's preflight
`sb config generate` failed (first start now seeds it from the
`statbus-custom-certs` Secret), and the pre-upgrade snapshot kept
postgres's owner and mode 0700, so the upgrader could not add the
operator-configuration snapshot and rolled back (the snapshot now
belongs to the pod's user, as the server's helper container leaves it).
The rollback itself ran cleanly end to end.

## Clean ship

The branch moves to this model completely. No compatibility path, flag or
fallback keeps the image-carried version alive. Deleted in the same series:

- the bridge first-install step;
- the pod-specific version-change handover in `cli/internal/upgrade`;
- the `sb`, migrations, seed data and chart copies in `postgres/Dockerfile`
  and their build contexts in `images.yaml`;
- the hidden `sb proto-upgrade` command and `cli/internal/protoupgrade`;
- descriptions of the old model in the other design notes, `test/k8s/README.md`
  and `doc/kubernetes-install.md`, which point here instead.

## One installer and platform selection (0c9xx0)

`install.sh` is the one installer for both platforms. `--server` installs on
the host it runs on. `--k8s` runs from a workstation with `kubectl` and drives
`sb install --k8s`, which seals, applies, grants and waits until the
`statbus-upgrader` pod reports installed. Without a flag it asks. On first
start the `statbus-upgrader` image runs the same fresh/rescue path.

Each `sb` verb that means the same on both platforms is one command. The
platform is chosen by separate blocks that snap together:

- **auto mode**: detection reads the environment and names the platform, or
  stops clearly when the evidence is ambiguous;
- **forced mode**: `--server` or `--k8s` names it, taken as stated, and
  detection does not run, even where the environment contradicts it;
- **`sb platform`** prints what detection finds, its evidence, and whether a
  flag overrode it.

Forced mode exists for testing as much as for operators: tests declare the
platform, including combinations that never occur naturally (`--server` in a
pod, `--k8s` on a server), and assert that path's own clear failure. `sb k8s`
keeps only cluster wiring with no server counterpart: seal, apply, render,
grants.
