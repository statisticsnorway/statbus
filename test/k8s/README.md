# Kubernetes gate scenarios

The Kubernetes counterpart of [test/install-recovery](../install-recovery/README.md).
Each scenario drives a real StatBus site on a real cluster through one
upgrade, healthy or broken at one point, and asserts the state the site must
reach: the version it runs, its data, that the maintenance page is off, and
that it serves. Like the install-recovery harness, these cannot be reasoned
out: commit, push, let CI publish the images, run.

On Kubernetes the operator's one recovery lever is re-running the upgrader
the upgrader pod: deleting it makes the next one finish what the backup
volume records, as re-running `./sb install` does on a server. The
upgrader runs in Deployment `upgrader` (`kubectl exec deploy/upgrader --
sb k8s upgrade <version>`); the upgrade commit replaces that pod, so every
upgrade is finished by a pod that resumed it.

## Setup (one standalone box per stack, no LXD)

```sh
export STATBUS_CREDENTIALS_FILE=...           # holds HCLOUD_TOKEN
ops/k8s-box.sh flux up                        # or argo (k3s + Traefik + Argo CD)
source tmp/statbus-k8s-flux/env
ops/k8s/site-up.sh flux <site-dir> <version>  # a site from nothing
test/k8s/run.sh flux <site-dir> <scenario> <from> <to>
```

`up` also prepares a test prerequisite: Soft Serve in namespace `git`
stands in for the partner's Git host (repository `site`, a deploy key with
write access), and the env file names it in `STATBUS_SITE_REPO_URL`,
`STATBUS_SITE_DEPLOY_KEY`, `STATBUS_SITE_KNOWN_HOSTS` and
`STATBUS_SITE_PUSH_URL` (through the tunnel). `site-up.sh` takes only
those inputs, as it would a partner's GitLab.

`<site-dir>` is a StatBus checkout holding the site's `.env.config`,
`.env.credentials` and `.users.yml`. Logs: `tmp/k8s-gate/`.

## Scenarios

| Scenario | Die / break HERE | Must end THERE |
|---|---|---|
| `happy-upgrade` | nothing | runs `<to>`, data kept, maintenance off, serving |
| `missing-images` | `<to>` has no images | refused at preflight; still `<from>`, maintenance never on, data unchanged |
| `killed-after-commit` | the upgrader pod is deleted right after it pushed the version commit | the next upgrader pod finishes that upgrade: runs `<to>`, data kept, maintenance off |
| `failed-migration` | `<to>` carries a migration that changes data, then fails | rolled back: runs `<from>`, data as before the upgrade, maintenance off, serving |
| `killed-during-rollback` | as failed-migration, and the upgrader pod is deleted as its rollback starts | the next upgrader pod finishes the rollback (no new snapshot): runs `<from>`, data as before, maintenance off, serving |

`failed-migration` needs a `<to>` built with a failing migration (a
throwaway commit, reverted after the run; see the branch history of task
3rpv14 for the fixture).

## Results

Rows before 2026-12-02 10:00 ran the earlier design (upgrade Job, supervisor API).

| Date | Stack | Scenario | from -> to | Result |
|---|---|---|---|---|
| 2026-12-02 | argo (k3s 1.37, Traefik, Argo CD) | missing-images | f5088791 -> deadbeef | PASS |
| 2026-12-02 | flux (k3s 1.37, Flux) | missing-images | f5088791 -> deadbeef | PASS |
| 2026-12-02 | argo | happy-upgrade | f5088791 -> b470500e | PASS |
| 2026-12-02 | flux | happy-upgrade | f5088791 -> b470500e | PASS |
| 2026-12-02 | argo | killed-after-commit | b470500e -> aa8ade9a | PASS |
| 2026-12-02 | flux | failed-migration | b470500e -> 94b76f77 | PASS, but void: the fixture's UPDATE was refused by pg_safeupdate, so data never changed (rerun below) |
| 2026-12-02 | argo | failed-migration | aa8ade9a -> 94b76f77 | PASS, but void (same fixture defect) |
| 2026-12-02 | flux | killed-during-rollback | b470500e -> 94b76f77 | FAIL: the re-run took a new snapshot instead of finishing the rollback; fixed in e30c058d |
| 2026-12-02 | argo | failed-migration | aa8ade9a -> a1769fad | PASS (fixture changed data, then failed; snapshot restored) |
| 2026-12-02 | flux | failed-migration | b470500e -> a1769fad | PASS |
| 2026-12-02 | flux | killed-during-rollback | b470500e -> a1769fad | PASS |
| 2026-12-02 | argo | killed-during-rollback | aa8ade9a -> a1769fad | PASS |
| 2026-12-02 | flux | missing-images (upgrader pod) | 52d606d1 -> deadbeef | PASS |
| 2026-12-02 | flux | happy-upgrade (upgrader pod) | 52d606d1 -> 3ebeced9 | PASS: snapshot 1 s, commit, the new upgrader pod resumed 5 s later and finished |
| 2026-12-02 | flux | killed-after-commit (upgrader pod) | 3ebeced9 -> e27f9c08 | PASS |
| 2026-12-02 | flux | failed-migration (upgrader pod) | e27f9c08 -> cc3289b5 | PASS (fixture changed data, then failed; snapshot restored) |
| 2026-12-02 | flux | killed-during-rollback (upgrader pod) | e27f9c08 -> cc3289b5 | PASS: the next pod resumed at rolling-back, restored, finished |
| 2026-12-02 | argo | missing-images (upgrader pod) | 52d606d1 -> deadbeef | PASS |
| 2026-12-02 | argo | happy-upgrade (upgrader pod) | 52d606d1 -> 3ebeced9 | PASS |
| 2026-12-02 | argo | killed-after-commit (upgrader pod) | 3ebeced9 -> e27f9c08 | PASS |
| 2026-12-02 | argo | failed-migration (upgrader pod) | e27f9c08 -> cc3289b5 | PASS |
| 2026-12-02 | argo | killed-during-rollback (upgrader pod) | e27f9c08 -> cc3289b5 | FAIL: after the restore Argo CD retried the failed sync, its migrate hook ran the failing migration again over the restored data; fixed in 19497d8d (hold until Argo CD syncs the revert) |
| 2026-12-02 | argo | happy-upgrade (upgrader pod) | e27f9c08 -> f94f2d25 | PASS (f94f2d25 carries 19497d8d) |
| 2026-12-02 | argo | killed-during-rollback (upgrader pod) | f94f2d25 -> 2600fe59 | PASS |
| 2026-12-02 | argo | failed-migration (upgrader pod) | f94f2d25 -> 2600fe59 | PASS (a first run read "settled" before the state file existed; run.sh now waits for "Committed") |
| 2026-12-02 | argo | happy-upgrade (site repository given as URL, deploy key, known_hosts; box-prepared Soft Serve, fresh namespaces) | f94f2d25 -> cfa03a54 | PASS |
| 2026-12-02 | argo | happy-upgrade, upgrader grant applied by `sb k8s grants` | cfa03a54 -> 8052fd67 | PASS (4 min) |
| 2026-12-02 | argo | happy-upgrade, grant removed (403 on the Application) | 8052fd67 -> 5f56d953 | PASS (6 min): "No grant" logged per upgrader pod, applied judged from the workloads |
| 2026-12-02 | argo | missing-images (commit per step, D6) | 798e32fa -> deadbeef | PASS |
| 2026-12-02 | argo | happy-upgrade (commit per step) | 798e32fa -> 47bcecfe | PASS: services-off, db-off, snapshot, handover, the new upgrader pod resumed at db-up, migrate-up in the pod, start-services, health, maintenance-off (2.5 min) |
| 2026-12-02 | argo | killed-after-commit (commit per step) | 47bcecfe -> 798e32fa | PASS: pod killed after the handover, the next resumed at db-up |
| 2026-12-02 | argo | failed-migration (commit per step) | 798e32fa -> 3021c834 | PASS: migrate-up failed in the pod, rollback (old version all off, upgrader pinned), restore, all on, upgrader handed back. A first run was judged by a log follower that missed a pod still starting; run.sh now follows only running pods |
| 2026-12-02 | argo | killed-during-rollback (commit per step) | 798e32fa -> 3021c834 | PASS: the next pod resumed at step rollback, restored, finished |
| 2026-12-02 | flux | missing-images (commit per step) | 798e32fa -> deadbeef | PASS |
| 2026-12-02 | flux | happy-upgrade (commit per step) | 798e32fa -> 47bcecfe | PASS |
| 2026-12-02 | flux | killed-after-commit (commit per step) | 47bcecfe -> 798e32fa | PASS |
| 2026-12-02 | flux | failed-migration (commit per step) | 798e32fa -> 3021c834 | PASS |
| 2026-12-02 | flux | killed-during-rollback (commit per step) | 798e32fa -> 3021c834 | PASS |
| 2026-12-02 | flux | happy-upgrade, sb db supervise removed | 798e32fa -> 01775065 | FAIL, rolled back cleanly: db-0 ran the installed version's start-postgres.sh from a ConfigMap (re-exec into the removed supervisor). Fixed in 534d4f9e: the db image carries its own server files |
| 2026-12-02 | flux | happy-upgrade, PostgreSQL as PID 1 | 798e32fa -> 534d4f9e | PASS; deleting db-0 then logs "database system was shut down" (STOPSIGNAL SIGINT honoured, no crash recovery) |

## Not covered yet

A node restart during an upgrade step, and the upgrader pod killed during
the snapshot or the restore copy (its resume repeats the copy; the
scenario is not written yet).

## Server prototype of the same sequence

`sb proto-upgrade <commit>` (hidden, `cli/internal/protoupgrade`, a
PROTOTYPE) runs the same steps and marker on a Compose server, with
`docker compose stop`/`up` as "apply desired state" and sb's binary swap
plus exit 42 as the handover. The real `sb upgrade service` never calls it.
Run on the manual box (`ops/manual-box.sh`) under a transient unit:
`systemd-run --user --unit=statbus-proto-upgrade -p WorkingDirectory=$HOME/statbus
-p Restart=on-failure -p RestartForceExitStatus=42 -p SuccessExitStatus=42
$HOME/statbus/sb proto-upgrade <commit>`.

Results on the manual box (Ubuntu 26.04, setup.sh then install.sh
--commit a5978195), 2026-12-02: a5978195 -> c5c1caa4 PASS (1 min); the
new ./sb killed (SIGKILL) at db-up right after the handover, systemd
restarted it, it resumed and finished, data kept, site 200.
