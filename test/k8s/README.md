# Kubernetes gate scenarios

The Kubernetes counterpart of [test/install-recovery](../install-recovery/README.md).
Each scenario drives a real StatBus site on a real cluster through one
upgrade, healthy or broken at one point, and asserts the state the site must
reach: the version it runs, its data, that the maintenance page is off, and
that it serves. Like the install-recovery harness, these cannot be reasoned
out: commit, push, let CI publish the images, run.

On Kubernetes the operator's one recovery lever is re-running the upgrader
(`sb k8s upgrade <version>`, the Job in `ops/k8s/upgrade-job.yaml`), as
re-running `./sb install` is on a server.

## Setup (one standalone box per stack, no LXD)

```sh
export STATBUS_CREDENTIALS_FILE=...           # holds HCLOUD_TOKEN
ops/k8s-box.sh flux up                        # or argo (k3s + Traefik + Argo CD)
source tmp/statbus-k8s-flux/env
ops/k8s/site-up.sh flux <site-dir> <version>  # a site from nothing
test/k8s/run.sh flux <site-dir> <scenario> <from> <to>
```

`<site-dir>` is a StatBus checkout holding the site's `.env.config`,
`.env.credentials` and `.users.yml`. Logs: `tmp/k8s-gate/`.

## Scenarios

| Scenario | Die / break HERE | Must end THERE |
|---|---|---|
| `happy-upgrade` | nothing | runs `<to>`, data kept, maintenance off, serving |
| `missing-images` | `<to>` has no images | refused at preflight; still `<from>`, maintenance never on, data unchanged |
| `killed-after-commit` | the upgrade Job is deleted right after it pushed the version commit | a re-run upgrader finishes that upgrade: runs `<to>`, data kept, maintenance off |
| `failed-migration` | `<to>` carries a migration that changes data, then fails | rolled back: runs `<from>`, data as before the upgrade, maintenance off, serving |

`failed-migration` needs a `<to>` built with a failing migration (a
throwaway commit, reverted after the run; see the branch history of task
3rpv14 for the fixture).

## Results

| Date | Stack | Scenario | from -> to | Result |
|---|---|---|---|---|
| 2026-12-02 | argo (k3s 1.37, Traefik, Argo CD) | missing-images | f5088791 -> deadbeef | PASS |
| 2026-12-02 | flux (k3s 1.37, Flux) | missing-images | f5088791 -> deadbeef | PASS |
| 2026-12-02 | argo | happy-upgrade | f5088791 -> b470500e | PASS |
| 2026-12-02 | flux | happy-upgrade | f5088791 -> b470500e | PASS |
| 2026-12-02 | argo | killed-after-commit | b470500e -> aa8ade9a | PASS |
| 2026-12-02 | flux | failed-migration | b470500e -> 94b76f77 | PASS |
| 2026-12-02 | argo | failed-migration | aa8ade9a -> 94b76f77 | PASS |

## Not covered yet

The install-recovery catalogue also kills the box mid-backup, mid-migration
and mid-rollback, and runs the release's install script. On Kubernetes the
matching cuts are: the db pod killed during a snapshot or restore (the
supervisor's `pre-upgrade-syncing` state), the upgrader killed during its
rollback, and a node restart during the migrate Job. They need the same
runner with a kill at those points.
