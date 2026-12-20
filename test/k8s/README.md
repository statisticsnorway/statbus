# Kubernetes gate scenarios

The Kubernetes counterpart of [test/install-recovery](../install-recovery/README.md).
Each scenario drives a real StatBus site on a real cluster through one
upgrade, healthy or broken at one point, and asserts the state the site must
reach: the version it runs, its data, that the maintenance page is off, and
that it serves. Like the install-recovery harness, these cannot be reasoned
out: commit, push, let CI publish the images, run.

On Kubernetes the operator's recovery levers are a server's: `./sb install`
in the checkout of the `statbus-upgrader` pod, the site's host
([design](../../doc/design/k8s-host-pod.md)), and restarting that pod,
whose supervisor starts the upgrader's unit, which finishes what the
marker in `~/statbus/tmp` records. Upgrades start as on a server
(`kubectl exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb
upgrade apply <version>'`). The results below up to 2026-12-04 predate
this model: they ran the version's upgrader in the db image, whose
version commit replaced the pod. Rows from 2026-12-05 run the host pod.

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

All the gates on one box, each on a site installed from nothing at
`<from>` (`test/k8s/gate-site.sh`: a host-pod site cannot go back to an
earlier version in place, as a server cannot), with fixtures from
`test/k8s/gate-fixtures.sh <from>`:

```sh
test/k8s/gates.sh <flux|argo> FROM HAPPY FRAME FAILING NOIMG UNSIGNED RUNSHA
```

One job changes a box at a time: `gates.sh`, `gate-mirror.sh`,
`ops/k8s/site-up.sh` and `ops/k8s-box.sh` up, rebuild and down claim the
box (`ops/k8s-box.sh <box> claim|unclaim JOB`), and while another job holds
it they refuse with exit 43, naming the holder. A gate set's site-ups run
under the set's claim (`K8S_BOX_CLAIM`). `test/k8s/box-claim-test.sh` tests
the claim without a box.

Before paying for a box, `test/k8s/selftest.sh` runs every scenario of
`run.sh` against a fake cluster (a `kubectl` and `curl` on `PATH` whose
upgrader plays the log lines the real one writes and parks at armed fault
points). It proves the harness's decisions, such as a kill landing while
the upgrader is parked at its fault point, not the cluster's behaviour.

The two kill scenarios arm a fault point (`cli/internal/inject`), as the
server recovery arcs do: `run.sh` writes the drop-in
`~/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf` with
`STATBUS_INJECT_AT=<class>`, a release file, `TimeoutStopSec=5s` and
`WatchdogSec=0` (the parked upgrader stays parked however slow the
harness), and restarts the unit. The
upgrader parks at that point; `run.sh` keeps the pod's log, deletes the pod
there, then removes the release file and the drop-in in the next pod, which
carries on.

The gate scripts put `test/k8s/bin` first on `PATH`: its `kubectl` repeats a
call that never reached the API server while the laptop's tunnel is down,
for the scripts and the `sb` they run.

## Scenarios

| Scenario | Die / break HERE | Must end THERE |
|---|---|---|
| `happy-upgrade` | nothing | runs `<to>`, data kept, maintenance off, serving; the upgrader pod runs `<to>`'s `statbus-upgrader` by digest: the same pod when `<from>`'s frame has that digest (`HAPPY`), a new one when it differs (`FRAME`, 0edbym) |
| `missing-images` | `<to>` has no images | held: row scheduled with images `building`; still `<from>`, maintenance never on, data unchanged |
| `unsigned-target` | no trusted signer signed `<to>` | refused for its signature; still `<from>`, maintenance never on, data unchanged |
| `killed-after-commit` | the upgrader pod is deleted right after the upgrader put `<to>`'s `./sb` in the checkout (fault point `pod-deleted-after-binary-swap`), a server's commit point | the next upgrader pod finishes that upgrade: runs `<to>`, data kept, maintenance off |
| `killed-during-binary-swap` | the upgrade service is killed once after it put `<to>`'s `./sb` in the checkout, before its commit point (one-shot fault point `killed-by-system-during-binary-swap`); the supervisor restarts it in the same pod, as systemd does on a server | rolled back: runs `<from>`, checkout HEAD, `./sb --version` and db.migration as before the upgrade, data unchanged, maintenance off, serving (2rex64) |
| `failed-migration` | `<to>` carries a migration that changes data, then one that fails | rolled back: runs `<from>`, data as before the upgrade, maintenance off, serving; no app or worker pod runs from the rollback's start until it has restored the data and the checkout; the rollback's db stop takes at most 30 s and the db's next start is clean (1qdkwf) |
| `killed-during-rollback` | as failed-migration, and the upgrader pod is deleted while the rollback restores the snapshot (fault point `pod-deleted-during-rollback-restore`) | the next upgrader pod continues the rollback from its durable marker and restores again: runs `<from>`, data as before, maintenance off, serving; db stop and start as failed-migration |
| `drifted-role-password` | the database holds another password for `authenticator` than `.env` (no upgrade; `gates.sh` passes `<from>` as `<to>`) | `./sb install` in the upgrader pod reports the repair, `authenticator` logs in with the `.env` password again, still `<from>`, data unchanged, serving (6jckre) |
| `install-repairs-rollback` | as failed-migration, and while the upgrader is parked in the rollback's restore the operator runs `./sb install` in the upgrader pod | install stops the upgrader, reports "Repairing upgrade" and finishes the rollback (exit 0, or 75 for a rollback it finished): runs `<from>`, checkout and `./sb` at `<from>`, data as before, maintenance off, serving, upgrader active again (c1b7dx check 7) |

Every scenario ends with no marker in the checkout and the upgrader unit
active (`./sb upgrader status` in the pod). A scenario reads the upgrader
pods' logs from its own start only (`--since-time` from the pod's clock):
an earlier scenario's lines in the same pod never trigger a kill.

`failed-migration` needs a `<to>` built with a failing migration
(`test/k8s/gate-fixtures.sh`: one migration changes data and commits with its
`db.migration` row, the next fails, since each migration is one transaction).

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
| 2026-12-05 | argo (host pod) | first start from nothing | a4fc6c08 | FAIL: the upgrader unit's pre-flight found no site certificate in the checkout; fixed in a6939da8 (first start seeds it) |
| 2026-12-05 | argo (host pod) | happy-upgrade, by hand | a4fc6c08 -> a6939da8 | FAIL, rolled back cleanly: the snapshot kept postgres's owner, the pod's user could not write it; fixed in 69e33425 |
| 2026-12-05 | argo (host pod) | first start from nothing | 9c17cd14 | PASS |
| 2026-12-05 | argo (host pod) | happy-upgrade, by hand | 9c17cd14 -> 42309749 | FAIL: row completed, then the post-upgrade fixup stopped its own parent (5 min hang); fixed in fcaea2f3 |
| 2026-12-05 | argo (host pod) | happy-upgrade | 42309749 -> fcaea2f3 | PASS |
| 2026-12-05 | argo (host pod) | missing-images | fcaea2f3 -> a2d02b9e | PASS |
| 2026-12-05 | argo (host pod) | unsigned-target | fcaea2f3 -> bfe369de | PASS |
| 2026-12-05 | argo (host pod) | failed-migration, by hand | fcaea2f3 -> dafebc0c, 0bceb974 -> 5b4f884f | FAIL: data restored, then the source's services refused to start (mixed-era identities: the db-only recreate moved every workload to the target); fixed in 05e9329c and a99ac04f (per-service versions) |
| 2026-12-05 | flux (host pod) | first start from nothing | 0bceb974 | FAIL: `STATBUS_REGISTRY is not set` (a Flux `valuesFiles` drops the chart's values.yaml); fixed in 2e01b47d |
| 2026-12-05 | flux (host pod) | first start from nothing | 2e01b47d | PASS (2.5 min) |
| 2026-12-05 | flux (host pod) | happy-upgrade | 2e01b47d -> a99ac04f | PASS |
| 2026-12-05 | argo (host pod) | failed-migration, by hand | a99ac04f -> 4cd3b9c2 | PASS: row rolled_back, data as before, site 200 |
| 2026-12-05 | flux (host pod) | failed-migration, by hand | a99ac04f -> 4cd3b9c2 | PASS |
| 2026-12-05 | argo (host pod) | killed-after-commit, by hand | 903ff377 -> 50b70ee6 | PASS: pod deleted at `Replacing ./sb with the`, the next pod finished |
| 2026-12-05 | flux (host pod) | killed-during-rollback, by hand | a99ac04f -> 4cd3b9c2 | PASS: pod deleted at `Restoring database from`, the next pod continued from the rollback marker. A first try of both kills was void: its trigger matched the previous walk's lines; run.sh now reads only the scenario's |
| 2026-12-05 | argo and flux (host pod) | all six by `gates.sh` (each on a site from nothing, scripts e167dcd0) | 45c2029e -> 787bf1c6 (no images), ad37bee6 (unsigned), b44867a0 (happy, killed-after-commit), 877b00fd (failed-migration, killed-during-rollback) | PASS, 12 of 12 (16:27-17:14). The kills landed 1 s after their trigger lines. Found on the way: one flux first start restarted twice before it installed (the db switch's 2 min budget ran out with db-0 not ready) |
| 2026-12-16 | argo (host pod) | killed-after-commit, by hand, fault point | f4b9db22 -> a822470e | FAIL: the class sat before the PostSwap stamp, so the next pod rolled back (INSTALL_PRECONDITION_FAILED); moved to the commit point in 388562c9. Found: that rollback leaves the target's ./sb on the source checkout (2rex64) |
| 2026-12-16 | flux (host pod) | killed-during-rollback, by hand, fault point | f4b9db22 -> d0ae5f0b | PASS: restored again in the next pod, rolled_back, data as before. Found: the rollback's db stop waits 120 s and SIGKILLs postgres (1qdkwf) |
| 2026-12-16 | argo and flux (host pod) | first start from nothing | f4b9db22, 388562c9 | FAIL: rest restarted once in 3 of 4 (its first db connect hung past its liveness budget, y5pyp5); fixed in 488292e8 (rest, app, worker start after the db answers) |
| 2026-12-16 | argo and flux (host pod) | first start from nothing | 488292e8 | PASS, zero pod restarts in 6 sites |
| 2026-12-16 | argo (host pod) | killed-after-commit, run.sh, fault point | 388562c9 -> 249699d9 | void: the laptop's tunnel dropped for 10 min while the upgrader was parked, so the pod was never deleted; the unit watchdog aborted the parked process instead. Fixed in 76fc1f1a and 12728a9c (WatchdogSec=0 in the drop-in, kubectl that waits out a dropped tunnel) |
| 2026-12-16 | flux (host pod) | killed-during-rollback, run.sh, fault point | 488292e8 -> 6f5fb8a8 | FAIL in the harness only (site ended right): the followed log of the parked pod stopped at the exit-42 handover; fixed in 99d3d1f2 (the parked pod's whole log is kept) |
| 2026-12-16 | argo and flux (host pod) | killed-after-commit and killed-during-rollback by `gates.sh` (each on a site from nothing, scripts 12728a9c) | 488292e8 -> e2994cd4 (happy), 6f5fb8a8 (failing) | PASS, 4 of 4 (18:49-19:15). Each pod deleted while parked at its fault point |
| 2026-12-17 | argo (host pod), air-gap level 1 | all six by `gates.sh` with `K8S_GATE_AIRGAP=1` (scripts 12728a9c) | 12728a9c -> d47a80f2 (no images), 98f01553 (unsigned), a8c52527 (happy, killed-after-commit), e827c211 (failed-migration, killed-during-rollback) | PASS, 6 of 6 (12:14-12:54), node outbound 80/443 blocked, every image through Zot |
| 2026-12-17 | flux (host pod), air-gap level 1 | all six by `gates.sh` with `K8S_GATE_AIRGAP=1` (scripts 12728a9c) | as argo; no images dda31a2f (a fresh fixture) | PASS, 6 of 6 (13:01-13:48). A first run stopped at site-up: k3s's load balancer image (rancher/klipper-lb) came from docker.io past the mirror, which argo had cached from traefik; zot-up.sh routes the node's docker.io pulls through Zot since 0f177335 (red, then green, on flux) |
| 2026-12-17 | argo and flux (host pod), air-gap level 1 | happy-upgrade scheduled as the web UI does (`K8S_GATE_START=ui`, namespace-admin kubeconfig) | 12728a9c -> a8c52527 | PASS, 2 of 2 (13:02, 13:53): ui-schedule logged in through the site's HTTPS URL, `upgrade_schedule` -> scheduled, the upgrader ran it |
| 2026-12-17 | argo (host pod) | one-shot kill at `killed-by-system-during-binary-swap`, by hand (2rex64 check 2) | 24f5e1d6 -> f49e5db7 | PASS: the supervisor restarted the killed service in the pod, `Restoring ./sb from ./sb.old ... ok`, rolled_back; checkout, `./sb --version` and db.migration at the source |
| 2026-12-17 | flux (host pod) | failed-migration, run.sh (1qdkwf check 1) | 24f5e1d6 -> fc9c7a05 | FAIL in the fixture: the db stop took 3 s and the next start was clean (1qdkwf holds), but the rollback stopped at ROLLBACK_SCHEMA_FLOOR_FAILED: the fixture's migration (20261202235000) sat below the daemon floor the master merge raised to 20261216183000, so the floor replay ran it again (k7ajs4). Fixtures version it at creation since 8552fb07 |
| 2026-12-17 | flux and argo (host pod) | failed-migration (flux), killed-during-rollback (argo), run.sh | 24f5e1d6 -> 514272bc | PASS, 2 of 2 (17:00, 17:02) with the fixture's migration after the floor; rollback db stop 2 s |
| 2026-12-17 | argo (host pod) | killed-during-binary-swap and failed-migration with its db-stop check, run.sh 2527c02d (akwj9e), before both fixes | 12728a9c -> 9d39778d, b6c6b145 | FAIL as intended (21:40, 21:51): `./sb` left at the target (2rex64); the rollback's db stop took 122 s (1qdkwf) |
| 2026-12-17 | argo (host pod) | the same two, after both fixes | 24f5e1d6 -> 45d4d0a5, 9fca7893 | PASS, 2 of 2 (22:17, 22:25): checkout, `./sb` and database at the source; db off in 2 s, clean start |
| 2026-12-17 | argo and flux (host pod) | all seven by `gates.sh` (each on a site from nothing, scripts 83d96db7, akwj9e check 3) | 83d96db7 -> 43ac6d12 (no images), 141a5d6c (unsigned), 73a995ff (happy, killed-after-commit, killed-during-binary-swap), c07a397e (failed-migration, killed-during-rollback) | PASS, 14 of 14 (22:48-23:43) |
| 2026-12-17 | argo (host pod) | drifted-role-password, run.sh ab270737 (6jckre), before the fix | 83d96db7 | FAIL as intended (23:44): the pod's install logged `Could not compare the database role passwords with .env ... exec: "docker": executable file not found` |
| 2026-12-17 | flux (host pod) | drifted-role-password after the fix, on a site from nothing | ab270737 | PASS (23:49): `./sb install` reported the repair of authenticator's password, which then logs in with the `.env` password |
| 2026-12-18 | argo and flux (host pod) | install-repairs-rollback, run.sh 1cafe869 (c1b7dx check 7), each on a site from nothing | ab270737 -> 3128e717 | PASS, 2 of 2 (00:10, 00:12): install stopped the parked upgrader, finished the rollback and exited 75; the upgrader it restarted met install's advisory lock once and the supervisor restarted it |
| 2026-12-18 | flux (host pod) | happy-upgrade, run.sh d5c9553c (9ffe6m), before the settings write | 7b1f2732 -> 17415471 (adds `.env` key K8S_GATE_SETTING) | FAIL as intended (01:09): the upgrade completed but the app ran without the new key, and `PUBLIC_STATBUS_COMMIT_SHORT` named the source |
| 2026-12-18 | flux (host pod) | site from nothing at d5c9553c | d5c9553c | FAIL (01:42): `statbus-upgrader` restarted while installing. The first start's settings write replaced db-0 under its migrations, because the start's await accepted the old ready pod. Fixed in 2b96a889 (the await wants the template's `statbus/settings`) |
| 2026-12-18 | argo and flux (host pod) | all nine by `gates.sh` (each on a site from nothing, scripts 0d9b765d): the seven, install-repairs-rollback and drifted-role-password. happy-upgrade also checks the new setting in the app pod and the support bundle's db log and upgrader journal (c1b7dx, ap7ydw); failed-migration checks the settings Secrets are restored (9ffe6m) | 7ba3a9f2 -> 826d6c01 (no images), e57d2d34 (unsigned), 5475b29a (happy, killed-after-commit, killed-during-binary-swap), fa5d0ee0 (failed-migration, killed-during-rollback, install-repairs-rollback) | PASS, 18 of 18 (02:46-04:01) |
| 2026-12-18 | argo and flux (host pod) | the nine, and happy-upgrade to a target with a frame of its own, by `gates.sh` (scripts 411ab007, gate-site 1436aa64): the upgrader pod runs statbus-upgrader by digest and moves only when the frame's digest changes (0edbym) | 411ab007 -> 05e4436f (no images), d81bc311 (unsigned), 761b2065 (happy: same frame 07fdcc55, the pod stayed), 201b65a1 (frame: 5c80cde1, the pod moved), 38ebf21a (failing) | PASS, 20 of 20 (07:59-09:10). A first run stopped at site-up: gate-site's rollout wait wanted the upgrader at a version tag; fixed in 1436aa64 |
| 2026-12-18 | argo and flux (host pod) | the ten by `gates.sh`, each site installed from nothing by `site-up.sh` running `./sb install --k8s`, the workstation install (scripts a2e74671, 0c9xx0) | a2e74671 -> 3bca8311 (no images), e5cde845 (unsigned), 76abb0cf (happy), 028dfbe3 (frame), 70a17add (failing) | PASS, 20 of 20 (09:57-11:17) |
| 2026-12-18 | argo and flux (host pod) | the ten at 223168ab (scripts 223168ab; drifted-role-password again with scripts 1d39dd9f) | 223168ab -> 61d1700d (no images), 6413a4ff (unsigned), db4bbb36 (happy), ff04098e (frame), f5ea5d57 (failing) | PASS, 20 of 20 (11:51-13:23). With scripts 223168ab, flux's drifted-role-password passed in run.sh and then failed gates.sh's end state: the upgrader unit was still activating, as ./sb install leaves it starting. run.sh now waits for it (1d39dd9f, selftest red then green); the rerun passed on both |

## Not covered yet

A node restart during an upgrade step, and the upgrader pod killed during
the pre-upgrade snapshot copy.

