---
id: 0wf7wx
title: "Upgrader pod as a small host: statbus-upgrader image + checkout volume"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
group: ""
rank: "zzzzzzzzzzyq"
created: 2026-12-04
updated: 2026-12-04
doing_since: "2026-12-04T18:21"
stage: "asked"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
asked_what: "A or B? A: the pod answers systemctl, journalctl and loginctl through the supervisor, and sb's server code runs unchanged. That is built locally (99c5795b7) and deletes Host. B: sb calls the supervisor through a Host interface, which adds a Kubernetes branch at each systemctl call. I recommend A because it keeps one code path. B means restoring Host and rewriting those calls."
asked_for: "jhf"
asked_since: "2026-12-04T19:14"
asked_by: "snail"
asked_check: "10"
---

## Goal
The Kubernetes upgrader pod runs the same upgrade code path and the same db image as servers.

## Purpose
Servers and Kubernetes run one upgrade code path and one db image, so a fix or a test on one platform holds on the other (owner decision 2026-12-04, doc/design/k8s-host-pod.md).

## Principle
One pod, still called statbus-upgrader, standing in for the server host; one upgrade code path. The supervisor mirrors only what the upgrader relies on from systemd (restart, stop timeout, notify) and does not pretend to be systemd: it has its own verbs on its control socket. sb manages the upgrader through UpgraderManager on both platforms (systemd on a server, the supervisor in the pod). The image is tagged by its own version and changes only when the frame changes.

## Details
Model: the statbus-upgrader image (a small Go supervisor as PID 1, git, rsync, ca-certificates, a shell) runs ./sb upgrade service from a checkout volume at the server's path, with sb from statbus-sb:<commit>. Order (design note): 1 supervisor program + image with stop/start/status and unit tests; 2 UpgraderManager: sb install stops and starts the upgrader through the supervisor interface (systemd on a server); 3 chart: statbus-upgrader image + checkout volume, db image loses sb/migrations/dbseed/chart/rsync/ssh; 4 first install in the pod: clone, verify signature, fetch sb, ./sb install (replaces the bridge first-install step); 5 delete everything the old model needed (the clean-ship check) in the same series, no compatibility path; 6 walk each gate by hand on one box, then counted runs. Level 2 later via a signed statbus-source:<commit> image (4adjhc). Evidence behind the decision: arcs run 47206839999 could not build the branch's db image with master's workflows; handover defects fixed in c998a0709 and 4577fafda. Branch state at handoff: feat/k8s-prototype 715d7d799 includes 3804651c0 (k8s sequence deleted), f398e90ee (wmjjy4 follow-ups), ec8361f4b (dead Docker wrappers), 164827d3a (Argo Unstick in await), none walked on a box yet. Why the host pod: carrying the version in images made the db image differ from servers, blocked the server arcs on the branch, gave the pod its own version-change path with its own defects, and left sb install unable to stop the upgrader (PID 1).

## Depends on

## Acceptance
- [x] The db image built from the branch is the same image servers run (no sb, migrations, dbseed, chart, rsync or ssh added)
- [x] The upgrader pod runs the statbus-upgrader image; ./sb upgrade service runs as the supervisor's child from a checkout volume, with sb from statbus-sb:<commit>
- [ ] ~~./sb install run in the pod stops the upgrader through the supervisor before repairing and starts it after, as it stops the systemd unit on a server~~ (not relevant: Reworded as check 11 to name UpgraderManager, the owner's option B, snail, 2026-12-04)
- [x] A first install on a fresh Kubernetes box needs no bridge step: clone, signature check, sb fetch, ./sb install
- [x] The six k8s gates, the UI gate and the level 1 air-gap gates pass on argo and flux with the new pod
- [ ] The server ladder (smoke, lxd-fleet, all arcs) passes on the branch tip FROM the latest stable
- [ ] ~~Clean ship: no code, chart value, workflow step or doc for the replaced model remains: the bridge first-install step, the pod-specific version-change handover in service.go/runtime.go, the sb/migrations/dbseed/chart copies in postgres/Dockerfile and their images.yaml contexts, the hidden proto-upgrade command and cli/internal/protoupgrade, and the pause/job install options; grep for each finds only history~~ (not relevant: Reworded as check 9: pause/job were design options, never implemented, snail, 2026-12-04)
- [x] Design docs describe only the host-pod model: k8s-host-pod.md is the reference, and kubernetes-helm-argo.md, one-upgrader-inventory.md, registry-only-release.md, test/k8s/README.md and doc/kubernetes-install.md are updated or point to it
- [x] Clean ship: nothing the replaced model needed remains in code, chart, workflows or docs: the bridge first-install step, the pod-specific version-change handover in service.go/runtime.go, the sb/migrations/dbseed/chart copies in postgres/Dockerfile and their images.yaml contexts, the hidden proto-upgrade command and cli/internal/protoupgrade; a grep for each finds only history
- [x] [Owner] The owner's answer to A (pod speaks systemd's interface through systemctl/journalctl/loginctl shims, sb unchanged) or B (sb calls the supervisor through Host) is recorded in k8s-host-pod.md; the chart checkout volume, first start and sb install in the pod are built only after it
- [x] ./sb install run in the pod stops the upgrader through UpgraderManager (the supervisor implementation) before repairing and starts it after, as it stops the systemd unit on a server

## Questions
- 2026-12-04T19:14 question 1 by snail to jhf (check 10):
  A or B? A: the pod answers systemctl, journalctl and loginctl through the supervisor, and sb's server code runs unchanged. That is built locally (99c5795b7) and deletes Host. B: sb calls the supervisor through a Host interface, which adds a Kubernetes branch at each systemctl call. I recommend A because it keeps one code path. B means restoring Host and rewriting those calls.

## Notes


Coordination: report to hibiscus (cross-swarm DM) when 0wf7wx milestones land and before anything goes to master. Bundle journal pattern issue filed by hibiscus as ap7ydw.


2026-12-04 18:15 snail: local, unpushed commits: 99c5795b7 (Host collapse, A built before the owner answered), 5b8d42761 (proto-upgrade deleted), 63047774d (db image master's again, rsync --super). Gate fixes: compose authority inventory back to master's service.go sites plus supervisor spawn. Paused on the owner's A/B answer: chart checkout volume, first start in the pod, sb install in the pod. Known follow-up: the pod now runs ./sb config generate during upgrades (server parity); a version's new .env keys reach the other pods only after sb k8s seal.
Constraint (moved from Principle): no servers run while the owner travels; nothing builds before the owner's go.
check 10: Owner answered in console 2026-12-04 18:28: B, by least surprise (a fake systemd looks like the real thing but is not); name like Upgrader or ManageUpgrader. Recorded in doc/design/k8s-host-pod.md (b2ad082f9); interface UpgraderManager.
check 1: git diff --stat e6f8ad5d3 (merge-base with master) a32bfcc40 -- postgres/ is empty: postgres/Dockerfile, docker-compose.yml and start-postgres.sh are master's (63047774d, a32bfcc40); images.yaml has no db build-contexts. The db pod reads postgresql.conf, pg_hba.conf, init-db.sh, start-postgres.sh and sb from the checkout, as Compose mounts them (chart commit after 82c8d02ef).
check 8: e50f6e11e: kubernetes-install.md describes the statbus-upgrader pod, home volume, first start, upgrade and repair through ~/statbus; test/k8s/README.md names the new levers; kubernetes-helm-argo.md, one-upgrader-inventory.md and registry-only-release.md carry a pointer to k8s-host-pod.md where they describe the replaced model; local link check found no broken links.
check 9: git grep on cli helm ops .github test/k8s/*.sh at a32bfcc40 finds no proto-upgrade/protoupgrade, upgraderVersion, Runtime.Handover, statbus-tmp, /statbus/tmp or deploy/upgrader; postgres/ equals master's; the bridge first-install step was deleted with the Host collapse (99c5795b7). Remaining 'bridge'/'Handover' hits are the server's staged handover and test tokens.
Milestone 2026-12-04 22:07: steps 1-5 of the design built and pushed to feat/k8s-prototype (a4fc6c089). Commits: e4c6833c8 (./sb install in the pod; registry package), 82c8d02ef (first start: clone COMMIT_SHORT of the sealed .env, seed config once, fetch statbus-sb, ./sb install; supervisor Manager.Run), chart commit (statbus-upgrader Deployment, PVC upgrader-home, fsGroup 1000 OnRootMismatch, db reads its server files and sb from the checkout read-only, upgrader no longer optional), 108feb1b5 (Images builds statbus-upgrader per commit; version tag published once from master), e50f6e11e (docs), a32bfcc40 (start-postgres.sh master's), a4fc6c089 (63 golangci-lint findings fixed). Evidence: local full Go suite green; go-test.yaml run 47434406507 success (go test + golangci-lint); Images run 47419271957 success incl. statbus-upgrader amd64/arm64 and manifest. Not yet: a box walk (checks 2, 4, 11 need an observed pod), gates (5), server ladder (6). Branch gate walks must set upgrader.version to a commit tag until master publishes statbus-upgrader:1.
Box walk 2026-12-05 00:01: upgrade a4fc6c08 -> a6939da8 rolled back (BACKUP_FAILED). pre-upgrade-syncing kept postgres's uid 999 and mode 0700 (rsync --numeric-ids), so the upgrader (uid 1000) could not write operator-config.tmp into it. Server parity: the helper container chowns to the deploy user and chmods u=rwX,go=rX. Fixed in 69e33425e (GitRuntime.SnapshotData --chown=uid:gid --chmod=u=rwX,go=rX), prototyped in the pod first. The rollback ran cleanly end to end (db on, services on, maintenance off, row rolled_back). Bundle: tmp/k8s-walk-0wf7wx/rollback-a6939da8.bundle.txt. Re-walk: fresh site at 9c17cd14, upgrade to 42309749.
check 2: Box walk 2026-12-05 (argo, fresh namespace, 9c17cd14): pod PID 1 /usr/local/bin/statbus-upgrader as statbus; unit statbus-upgrader@statbus.service main process /home/statbus/statbus/sb upgrader run (Program /home/statbus/statbus/sb, the checkout on PVC upgrader-home); sb fetched from statbus-sb:<commit> by first start. Log tmp/k8s-walk-0wf7wx/site-up-9c17cd14.log
check 4: Box walk 2026-12-05 00:10-00:12: fresh namespace and fresh site repository, site-up.sh at 9c17cd14 with no manual step: first start cloned, checked out, seeded config and the provided cert, fetched sb, ./sb install verified HEAD against the trusted signer (jhf) and installed; 'First start: installed.' in 2m23s, unit active, scheduled backup ran, site answers 200.
check 11: Box walk 2026-12-05 00:22: ./sb install in the pod with the upgrader active printed 'Stopping the upgrader ... waiting for its main process to exit' / 'The upgrader has stopped.', supervisor journal Stopping/Stopped then Starting after install; unit active with a new main PID (2363). Log tmp/k8s-walk-0wf7wx/repair-install-2-active.log. The upgrader's own post-upgrade fixup install must not stop its parent: fixed in fcaea2f38 (deadlock seen in the walk), re-walk pending.
Walk 2026-12-05 00:15-00:48, defects and their tests (each fails on the fix's parent, passes after; logs in tmp/):
(1) a6939da81 first start seeds the provided cert: TestFirstStartInstallsOnce (before: tmp/test-firststart-cert-before.log).
(2) 69e33425e snapshot owned by the pod user: TestSnapshotDataBelongsToTheUpgrader in 091d3fe94 (needs GNU rsync 3; before: tmp/test-k8s-snapshot-before.log).
(3) fcaea2f38 post-upgrade fixup no longer stops its parent: TestK8sInstallBeginStopsTheUpgraderOnlyForTheOperator in b4b41808c (before: tmp/test-k8s-fixup-before.log). Walk: happy-upgrade 42309749 -> fcaea2f3 PASS.
(4) 05e9329ca rollback's source images follow the checkout: TestGitRuntimeRenderedServingImagesFollowTheCheckout (before: tmp/test-k8s-rendered-before.log). Walk: failed-migration fcaea2f3 -> dafebc0c restored data but ended ROLLBACK INCOMPLETE (mixed-era refusal); re-walk pending at 0bceb974.
(5) 0bceb974f the pod's ./sb install prints its error: TestK8sInstallPrintsItsError (before: tmp/test-k8s-install-error-before.log).
Gates on argo so far: happy-upgrade PASS, missing-images PASS, unsigned-target PASS (fcaea2f3).
Stopped 2026-12-05 01:56 (internet window); both boxes deleted. Branch tip 50b70ee6a: Go Test 47461554377 green (rsync/helm tests fail rather than skip on GitHub Actions, so they ran), Images green.
Walk results (all by hand on the host-pod model, logs tmp/k8s-walk-0wf7wx/, journal tmp/journal-k8s-walk.md):
- first start from nothing: argo 0bceb974, a99ac04f; flux 2e01b47d: installed, unit active, backup, 200.
- happy-upgrade: argo 42309749->fcaea2f3 PASS (run.sh); flux 2e01b47d->a99ac04f PASS (run.sh).
- missing-images, unsigned-target: argo fcaea2f3 PASS (run.sh).
- failed-migration a99ac04f->4cd3b9c2: PASS on argo and flux (rolled_back, data restored, maintenance off, 200).
- killed-after-commit (pod deleted at 'Replacing ./sb with the'): argo 903ff377->50b70ee6 PASS.
- killed-during-rollback (pod deleted at 'Restoring database from'): flux a99ac04f->4cd3b9c2 PASS.
Defect 7 fixed: a99ac04ff per-service version (<svc>CommitShort; Recreate moves only started services, as compose up --no-deps), TestDatabaseRecreateRendersOnlyTheDatabaseAtTheTarget red before / green after.
Not done (next): encode failed-migration and the two kill gates in test/k8s/run.sh for the host-pod model (watch_rollback_services and the kill points still name the old upgrader Deployment and 'Committed'/'Returning the site' lines); then all six gates on argo AND flux at one commit via gates.sh (gate-site.sh needs STATBUS_UPGRADER_VERSION and the -hostpod repo); UI gate and air-gap L1; k8s README results rows. Repair-install divergence noted on 0c9xx0.
2026-12-05 02:36 snail: encoded the hand walks (offline, pushed to the branch only). 500408c72: run.sh reads upgrader logs from t0 (pod clock, --since-time); killed-after-commit deletes at 'Replacing ./sb with the <to> binary', killed-during-rollback at 'Restoring database from'; rollback watch from 'Rolling back to the previous version' to 'Regenerating source-version configuration ... ok'; settled requires ./sb upgrader status (covers the 'activating' after the flux kill). New test/k8s/selftest.sh (fake kubectl/curl, pod log seeded with every trigger line from an earlier scenario): before, HEAD run.sh fails all three host-pod scenarios and the unwindowed variant kills in step 'snapshot' and passes an app started mid-rollback; after, 7/7 ok (tmp/test-k8s-selftest-*.log). 0ee4568d2: gate-site.sh sites from nothing per gate (a host-pod checkout cannot go back to FROM in place), STATBUS_UPGRADER_VERSION, -hostpod site repo; gates.sh end state requires an active unit; README rows for the walk. Next: gates.sh, all six on argo and flux at one SHA, when the owner opens a window. .env key propagation ticketed as 9ffe6m.
2026-12-05 05:11 snail: test/k8s/selftest.sh runs in Harness Selftest (a73af2b28: step, test/k8s/** PR path, workflow_dispatch). Branch run 47481742577 at a73af2b28 success, k8s step 7/7 ok.
2026-12-05 17:14 snail: check 5, six k8s gates part: 12/12 PASS at 45c2029e on argo and flux (gates.sh e167dcd0, each gate on a site from nothing; fixtures happy=b44867a0 failing=877b00fd noimg=787bf1c6 unsigned=ad37bee6). Summaries tmp/k8s-gate/summary-{argo,flux}.txt, logs tmp/k8s-gate/{argo,flux}-*.log. Check 5 stays open for the UI gate and air-gap level 1. Finding filed as eqhs2j (first start's db switch 2 min budget).
Kills by fault point (owner's decision 12-14), committed 5cb66b5bc + f4b9db222 on feat/k8s-prototype:
- Supervisor reads unit drop-ins as systemd (TestDropInsApplyAfterTheUnitFile, red/green tmp/test-dropins-*.log).
- Stall classes pod-deleted-after-binary-swap (after KillHere killed-by-system-during-binary-swap) and pod-deleted-during-rollback-restore (after restore-db-stall-watchdog); red/green tmp/test-inject-podclasses-*.log.
- run.sh arms via ~/.config/statbus-upgrader/statbus-upgrader@.service.d/inject.conf + ~/k8s-gate-fault-release, ./sb upgrader install/stop/start; waits for the INJECT line, deletes the pod, releases in the next pod.
- selftest red at HEAD run.sh 2/2 FAIL (deleted in step at-<class>), green 7/7 (tmp/test-k8s-selftest-faultpoints-*.log).
Box re-run needs new fixtures: the <from> sb must know the new classes (an older sb rejects an unknown STATBUS_INJECT_AT class), so happy/failing fixtures must be rebuilt on f4b9db222 or later.
CI at f4b9db222 all success: Go Test 49841796732, Harness Selftest 49841812454, app build & lint 49841658076, Images 49841658149. Next: re-run killed-after-commit and killed-during-rollback on argo+flux boxes with fixtures rebuilt on f4b9db222 (owner's go needed for boxes).
2026-12-16 box run (owner's go), fault-point kills. Gates by gates.sh@12728a9c, each on a site from nothing: argo and flux killed-after-commit + killed-during-rollback 4/4 PASS (488292e8 -> e2994cd4 / 6f5fb8a8, 18:49-19:15, summaries tmp/k8s-gate/summary-{argo,flux}.txt, record tmp/k8s-gate/run-f4b9db22.txt). Commits on the branch: 388562c9 (pod-deleted-after-binary-swap at the commit point, after the PostSwap stamp; the walk showed the old spot rolled back), 488292e8 (y5pyp5), 76fc1f1a + 12728a9c (WatchdogSec=0 in the drop-in; test/k8s/bin/kubectl waits out tunnel drops), 99d3d1f2 (parked pod's log kept), a0576b41 README. Selftest 9/9; CI green at 12728a9c (Harness Selftest, Images, lint) and 99d3d1f2 (Go Test). Found and filed: 2rex64 (pre-stamp kill leaves target ./sb on rolled-back checkout, shared code), 1qdkwf (db stop SIGKILL after 120 s on k8s), y5pyp5 (fixed). Boxes deleted 19:18, test/c1b7dx-* refs deleted.
check 5: 2026-12-17 on argo and flux (cpx42), scripts 12728a9c, FROM 12728a9c: the six gates at air-gap level 1 (gates.sh K8S_GATE_AIRGAP=1, node outbound 80/443 blocked, every image through Zot) PASS 6/6 on argo (12:14-12:54) and 6/6 on flux (13:01-13:48, after zot-up 0f177335f routed the node's docker.io pulls through Zot; first flux run stopped at site-up on rancher/klipper-lb). UI gate (K8S_GATE_START=ui, namespace-admin kubeconfig, ui-schedule -> scheduled) PASS on argo 13:02 and flux 13:53. Summaries tmp/k8s-gate/summary-{argo,flux}*.txt, record tmp/k8s-gate/run-1217.txt, README rows 24f5e1d66.
snail 16:23: boxes up again (owner's go) for 1qdkwf check 1 and 2rex64 check 2 on the merged branch (4d6cad0bf, tip 24f5e1d66).
snail 17:03: on the merged branch (24f5e1d6): 2rex64 check 2 and 1qdkwf check 1 walked green (both closed by hibiscus); failed-migration (flux) and killed-during-rollback (argo) PASS after fixtures version the failing migration at creation (8552fb07f; the old fixed version fell below the raised daemon floor, k7ajs4). Boxes deleted 17:03, test refs deleted. README rows in the next commit.
snail 22:27: server ladder started for check 6 (owner go 21:48): TO 83d96db74 (branch tip), FROM v2026.12.1. Rung 1 Go Test 50172727219, Fast Tests 50172732576, app build 50172709263, Images 50172708946; then smoke, then lxd-fleet and all arcs, stopping at the first failure (tmp/k8s-gate/ladder-drive.sh, log tmp/k8s-gate/ladder-83d96db7.txt). The branch stays frozen until the ladder's dispatches are done.
Check 6 run 2026-12-17/18 at ab270737 FROM v2026.12.1: Images 50177590286, Go Test 50178691337, Fast Tests 50178696495, app build 50177590317, smoke, lxd-fleet 50183978760 all success; arcs 50183983216 36/38. The 2 failures are master arc regressions (arcs identical on master): c-rollback-resurrection greps tmp/upgrade-logs (ac9968 moved logs to tmp/logs); restore-broke-reattempt expects exit 75 where 443d21453 made a degraded one-shot exit 1 (contract confirmed by hibiscus). piglet fixes both on master; then merge master, rerun those two arcs. Earlier try at 83d96db7 stopped at Fast Tests 50172732576 (400_import_benchmark, diff lost: 10wcf9); same SQL passed at ab270737.
piglet: arcs fixed 9c14b3a4b. c-rollback-resurrection read markers from tmp/upgrade-logs only (moved to tmp/logs, dcdb6201d); restore-broke-reattempt expected 75, one-shot degraded exits 1 (443d21453). Red both at 4e21f1cce (run 20261218T002725). The rerun exposed a k7ajs4 regression: the migration-set check needed the pre-upgrade ref and held at ROLLBACK_SCHEMA_FLOOR_FAILED, preempting the git-corrupt ROLLBACK INCOMPLETE terminal; fixed a809c0aa3 (check steps aside when the source commit does not resolve), unit test de262d351 red at f47141125 / green now. Green both at de262d351 (run 20261218T010138): ABORT exit 1, state=failed + ROLLBACK INCOMPLETE, attempts=1. Also 9bad36587 renames the rollback DB start wording. Logs: statbus_b tmp/0wf7wx/.
Seen on the flux box 2026-12-18 01:16 (snail), cause in the harness fixed (ddad7ed51, site-up waits for Flux to fetch the pushed commit): a first start interrupted part-way (the previous site's version began installing on fresh volumes and was replaced) left a database the next first start could not install over: migrate up failed on 20240210000000 'relation person_for_unit already exists', 8 restarts, never recovered. Evidence tmp/k8s-gate/site-flux-20261218T011610/. Open question for the host pod: should ./sb install (first start or rerun) recover a half-initialized database as a server's install recovers an unfinished initdb (.statbus-init-incomplete)? The earlier container's log is lost, so what it was doing when replaced is not known.
landed 9c14b3a on master 2026-12-17: arcs: read moved logs and the one-shot degraded exit (0wf7wx)
## History
- 2026-12-04T18:21 todo -> doing/active (take)
- 2026-12-04T19:14 doing/active -> doing/asked (ask)
