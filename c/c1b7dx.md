---
id: c1b7dx
title: "One upgrader: sb upgrade service drives Docker and Git through one apply"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzp3"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T01:48"
---

## Goal
Servers and Kubernetes run one upgrader, sb upgrade service, driving its platform only through the Runtime (Docker or Git).

## Purpose
Owner principle 2026-12-02: one way, minimal differences. Two upgraders would need every recovery bug found and fixed twice and would drift apart.

## Principle
Nothing ships or deploys until it is sound: one unified upgrade code path for servers and Kubernetes, every release gate and every k8s gate green (owner 2026-12-02 15:46). Work is continual prototyping and iteration toward that, never a partial go-live. The server upgrader grows into the one upgrader; the separate Kubernetes upgrader stays frozen as the proof of the steps and is deleted when replaced.

## Details
Plan (owner review 15:35): (1) Inventory every runtime touch in sb upgrade service (about 35 Docker/Compose/systemd calls in service.go, exec.go, containers.go) and sort into four jobs: apply a desired state, observe the real state, handover to the new version, maintenance marker; server-only host work stays outside. Written design, owner review before code. (2) Route those calls through a Docker implementation, one group per commit, behaviour identical, server tests and release gates green. (3) Git implementation of the same jobs; sb upgrade service runs in the upgrader pod; the five test/k8s gates pass on argo and flux; cli/internal/k8s keeps only the Git implementation. Prerequisites on 3rpv14: commit-per-step Kubernetes upgrader proven on both stacks, Compose apply prototype on the manual box. Decisions: hug notes on 3rpv14 2026-12-02 11:47-15:46; doc/design/kubernetes-helm-argo.md.

## Depends on
- 5y6670
- 0wf7wx
## Acceptance
- [ ] ~~sb upgrade service calls one apply interface with a Docker and a Git implementation~~ (not relevant: replaced by the check naming the Runtime jobs, snail, 2026-12-02)
- [x] The release ladder and install-recovery scenarios pass on the refactored server upgrader
- [x] An upgrade scheduled from the web UI runs on a Kubernetes site
- [x] [Owner] The owner approves doc/design/one-upgrader-inventory.md (approval recorded there; it starts the Docker routing, a rejection revises the inventory)
- [x] The six test/k8s gates (missing-images, unsigned-target, happy-upgrade, killed-after-commit, failed-migration, killed-during-rollback) pass on argo and on flux driven by sb upgrade service
- [x] cli/internal/k8s holds no upgrade sequence of its own (only the Git implementation)
- [x] On Kubernetes, ./sb install run in the upgrader pod finds and repairs an interrupted or broken upgrade, as on a server
- [x] sb k8s upgrade is gone from the CLI
- [x] The k8s gates start upgrades with sb upgrade schedule/apply, writing the upgrade row like the server tests
- [x] sb upgrade service drives its platform only through the Runtime interface (Apply, Observe, Logs, KilledForMemory, Handover, SetMaintenance, DataPaths), with a Docker and a Git implementation

## Notes

Step 1 draft: doc/design/one-upgrader-inventory.md.

Owner 2026-12-02 17:18: inventory plan approved without modification, with one naming decision: the step is called 'handover' systematically (not pivot): Handover in the interface, handover in docs, diagrams, code and test names.

check 5: owner approved 2026-12-02 17:18 in conversation, without modification apart from naming the step 'handover'; recorded in the inventory's Status (b6faeaeb)

Owner 2026-12-02 17:30: Kubernetes has no upgrade path of its own. The three ways are the same on both runtimes: (1) web UI writes the upgrade row, the upgrader is notified; (2) the CLI (sb upgrade schedule/apply, reached by ssh on a server and kubectl exec on Kubernetes) writes the same row; (3) ./sb install recovers a half-done or broken state. sb k8s upgrade was prototype scaffolding and goes away.

Step 2 group 1 (Maintenance) committed 5b6b4c013: Runtime interface (SetMaintenance only, grows per group) in runtime.go; dockerRuntime holds the unchanged body; Service.setMaintenance delegates via d.runtime() (nil rt = docker). go test ./internal/upgrade green. ./cmd/release TestImagesWorkflowCreatesDataOnlyPriorSeedWithPlaceholderCommand fails independently (workflow file check, not touched).

Step 2 group 2a 9139ecce0: Runtime.Logs + KilledForMemory (dbLogTail, captureContainerLogs, OOM state); KilledForMemory returns the state struct (classifier needs exit code + StartedAt). Group 2b c8ae65c6d: Runtime.Observe = compose ps -a --format json with staged observeError so verifyRecoveryClientsStopped, proxyContainerMissing, sourceServingContainerEntries keep their texts; parity table test vs old derivations. Docker-only image reads listed under 'Open for step 3' in the inventory. go test ./... green, pushed.

Step 2 group 3 6fdae69f9: Runtime.Apply(ctx, Desired{Stop, VerifyStoppedWithin}) = compose stop + compose.VerifyStopped; staged applyError; rollback, ReattemptRestore, stopAndVerifyRecoveryClients routed with identical error values/texts. executeUpgrade's two pre-backup stops left for group 4/5. go test ./... green, pushed.

Step 2 group 4: 4a e35c8929f executeUpgrade pre-backup stops via Apply; 4b c786381ee pulls + db starts (EnsureDBUp, step 8 pull, step 9 db up, pullImagesForCommitShort, startDatabaseAndItsProxy); 4c d82a721ea serving starts (step 11, flagless heal, parked convergence, park target/source starts, source serving + source db convergence, abortFailedPreBackupStop). Desired top level neutral (Stop, VerifyStoppedWithin, Pull, Start, Recreate, Timeout); Docker runner knobs nested in Desired.Docker. Structural recovery tests now treat a Desired with Recreate not false as a compose up. go test ./... green, pushed.

Step 2 groups 5+6: 5 4db8dc048 Handover(ctx, HandoverPlan{Commit callback}) with staged handoverError (procure/commit/transfer), executeUpgrade keeps rollbacks; selfUpdate has no callers, not routed. 6 8bed01ab3 DataPaths() = (db volume name, snapshot root). Inventory gains 'Step 2 as built'. go test ./... green, pushed. Next: check 2 on a real box (release ladder + install-recovery), coordinator to approve box creation.

Check 2 attempt: images 46946231539 green for 22470696c; smoke 46950538754 failed at its ref guard (LXD ladder scripts accept only vX.Y.Z-rc.N tags). No box was created. Asked the coordinator how to proceed (rc tag vs manual Hetzner runner).

Check 2 evidence (partial, Hetzner manual runner ./dev.sh test-install-recovery). Full run 455019hxz6 (log tmp/test-install-recovery-c1b7dx.log): 12 PASS / 18 FAIL. PASS with the step-2 HEAD binary: 1-boot-startup-timeout, 1-boot-concurrent-install, 3-postswap-worker-ddl-deadlock, 5-install-seed-on-populated (and the remaining PASSes: advisory-too-early, flag-stale-handoff, drifted-unit-reconciled ran v2026.12.0; bool-text-regression, database-route-interrupted, orphaned-db-volume-credentials, proxy-never-started, stage-b-pool-exhaustion). FAILs: 13 scenario release-tag preconditions; stage-e hcloud Primary IP limit; stage-a VM bootstrap; stage-c and stage-d stalled at [10/19] Images because the runner installed a moving HEAD (a70a786e, 5c4aa205) before their images were published (ticket 25p4xy). Confirming rerun: 5-install-stage-c-systemd-failed at 564485dd9 PASS (tmp/confirm-stage-c-head.log). Pre-routing baseline not runnable: rebased commit c57d83012 has no images.

Check 8 obligation (snail 22:48): cli/cmd/upgrade_k8s.go useKubernetes runs k8sInstallStep (first-install migrate up + users) before Service.Run as a bridge from upgrader-serve. S3.7 must delete it: sb install in the pod does the first install, as on servers.

parrot: 0da36e20a verifyArtifacts uses Runtime.ImagesPublished (pod has no docker, candidates stuck 'images still building', found by guppy on flux). Earlier commit: test/k8s run.sh applies the full SHA and missing-images asserts the image refusal, using fixture test/c1b7dx-no-images=90a886c9. go test ./... is green except STATBUS350 (5y6670). Argo re-site at 3a9b1a7a failed at site-up.sh line 189 (exit 127), routed to guppy.

parrot: 2fba5fa13 registry checks use the site's pull secret (Docker config; Basic for Zot, token for ghcr). Argo re-site at 8abe03694 running.

check 8: 8abe03694 removed k8sUpgradeCmd and its docs; go test ./... 26 ok, only STATBUS350 (5y6670)

parrot 05:06: gate-driven fixes, all on feat/k8s-prototype. Each commit's full suite is green except STATBUS350.
- registry from STATBUS_REGISTRY (6dfa5add5)
- upstream probe through HTTPS_PROXY (ebcd11d1f) and of the configured registry (df4dd01e7)
- disk check and quiesce through the Runtime (61c5583ec)
- kubelet imageID normalised to sha256 (e8e6c24ac)
- scheduled backup through the Runtime, pg_dump in the pod onto the snapshot volume (2efb7519f)
- source-era rendered images through the Runtime (59bcd37ad, the last Docker call in Service)
run.sh: settles on the row state; preconditions are no scheduled row and no marker; missing-images asserts the server contract (held scheduled, images building); unsigned uses a signed-off fixture with images; happy asserts the backup.
Dismissing a scheduled row fails: filed qat9qb.
Six gates are now running on argo and flux at 59bcd37a; fixtures happy 41b7169f, failing 6e3ce527, no-images b3564f42, unsigned 48939281. The stale parked markers on both test boxes were moved aside to /statbus/tmp/c1b7dx-cleared/.

S3.6-S3.9 step (calf): sb install in the upgrader pod has no Kubernetes repair path yet (install code has no Runtime); recovery guidance on Kubernetes (GitRuntime.InstallCommand) names kubectl -n <ns> exec deploy/upgrader -- ./sb install and says plainly it cannot repair yet. Make sb install repair in the pod, then drop the 'not yet' wording.

08:20 calf: upgrader CrashLoop on 'users create: ensure JWT secret' at cc24c0790 was NOT docker: DB read-only (SQLSTATE 25006) with upgrade row in_progress and no marker; the marker had been deleted by calf's diagnostic gate driver (test-box reset), a state the product never makes. Fixed in 2a9e0714b: bridge install step defers to the service's recovery when an upgrade is in flight or the DB is in the read-only window; users psql errors report SQLSTATE without SQL. Driver resets now only by letting the service recover, logged. S3.7 (sb install in the pod clears a park) is the next step after the six gates.

calf 11:05: flux walk found (1) host AppArmor stacked-label denies in-container signals: rsync backup deadlock; per-pod Unconfined db/upgrader/app/worker (89dae09a2, site-up 19c3f996d); (2) restored-DB wait passed on pod Ready while the Service had no endpoint: health now needs a ready EndpointSlice endpoint (c7a44ec90, test red/green); (3) server: sb install dead-ends on held rollback-restore-failed (1395y7). Flux reset by hand (marker removal + maintenance key), zero SQL; journal tmp/journal-k8s-walk.md.

Partner question for later (not this walk): when the upgrader itself has a defect mid-upgrade (here: warmup dialled Docker loopback in the pod, upgrade 21 paused forward), how does a fixed version take over a held upgrade? Today: manual reset; an outside site-up is refused by the era guard.

12:24 happy-upgrade walked clean on flux: upgrade 22 eb41b4a5 -> 4fc76172 in 2m15s by the pod alone (backup, switch, handover, health, maintenance off, read-only off). Next: encode, confirm on argo, walk failed-migration.

S3.7 design question (for the owner after the six gates): sb install in the pod must run the full install.Detect ladder (today runK8sInstall handles only a marker + the no-marker tail; a restore-reattemptable row got no replay on flux 12:56). The replay needs the upgrade service quiesced; a server stops the systemd unit, but in the pod the service is PID 1. Options: (a) install scales the upgrader Deployment to 0 and runs the replay from a one-off Job/pod with the same volumes, then scales back (the upgrader scales itself out); (b) install takes the service's session lock and the running service yields: on a lock request (NOTIFY) it releases its advisory lock and idles until install ends; (c) install asks the service to do the replay (NOTIFY upgrade_apply-like 'repair' channel), so the replay runs in the service process itself and install only follows the log. (c) keeps one process doing upgrades but changes install's semantics; (a) is closest to the server's stop-unit.

Partner gap (with the quiesce question, for the owner): on argo 13:16, after an operator moved the site's version during a held upgrade (row 17, started from 139f3b59; site moved to 5ae81385), sb install in the pod refuses: 'Starting services for the previous version ... failed: source serving era cannot be established: restored source compose reference for app is "ghcr.io/statisticsnorway/statbus-app:5ae81385", but the pre-upgrade source-image carrier recorded "ghcr.io/statisticsnorway/statbus-app:139f3b59"'. The row's guidance: '— ROLLBACK INCOMPLETE; services did not come back up. The system is in a degraded state; manual CLI recovery is required (kubectl -n statbus exec deploy/upgrader -- sb install); contact SSB support and involve your IT staff.' It names sb install, the very command that refused: a loop. No product command lets a person say 'the site's version is X' (accept the observed version as the source and close the upgrade). Recovery on argo was by hand (journal tmp/journal-k8s-walk.md 13:17).

13:21 failed-migration walked clean on flux (0299df4a -> a490147c, zero manual): restore, schema floor replay, Git back, previous version served, read-only and maintenance off. Next: driver on argo for the four known gates; killed-after-commit and killed-during-rollback walked by hand on flux first.

killed-during-rollback walk on flux RED: a pod delete after the restore was persisted as ROLLBACK_FAILED_DB_RESTORE (ctx cancel on SIGTERM), and the successor holds. Filed rh79ga. The k8s await now reports the stop honestly (59406c183).

Confirmation run at 0299df4a (not counted): flux 5/5, argo 4/5. argo missing-images failed on a reused fixture (row aged past manifestTimeout, product right). killed-during-rollback is red on rh79ga. Driver, site-up and fixtures are committed as test/k8s/gates.sh, gate-site.sh and gate-fixtures.sh (9da9d351c). The counted run uses committed copies at the tip after rh79ga is rebased in. Next after that: the UI gate on argo with the ns-admin kubeconfig.

check 5: Counted run 2026-12-03 20:11-20:37 at FROM 863a72af9, driver test/k8s/gates.sh + run.sh at c228a9c35, fresh fixtures (happy 19edc682, failing b0ab01a8, noimages 8e85461d made 20:05, unsigned ae3ab870), upgrades started with sb upgrade apply (sb upgrade service runs them). flux 6/6 PASS, argo 6/6 PASS: missing-images (held, site untouched), unsigned-target (refused, untouched), happy-upgrade (runs target, data kept, serving, scheduled backup on the snapshot volume), killed-after-commit (new pod finished), failed-migration (rolled back, data of before), killed-during-rollback (new pod finished the rollback). Each gate's end state judged clean by gates.sh; finals both boxes: all pods 1/1, maintenance empty, read-only off. Summary tmp/k8s-counted-2011-summary.txt, per-gate logs tmp/k8s-gate/. Boxes cpx42 (cx43 unavailable).

check 3: argo box (cpx42) 2026-12-03 20:52-20:55: test/k8s/run.sh (c228a9c35) with K8S_GATE_START=ui and the namespace-admin kubeconfig (ops/k8s/namespace-admin-kubeconfig.sh, ServiceAccount statbus-site-admin, no cluster rights): ui-schedule.sh logged in as the admin through https://statbus.5-222-20-19.sslip.io and called upgrade_schedule as the UI's Upgrade button does ('-> scheduled'); sb upgrade service ran it: PASS 'happy-upgrade (argo) runs 18e164e4, data kept, serving, scheduled backup on the snapshot volume' (tmp/k8s-gate/argo-happy-upgrade-18e164e4.log, tmp/k8s-ui-gate-argo-2048.log).

Check 10: the support bundle (upgrade.WriteBundleSections, cli/internal/upgrade/bundle.go) is the one remaining direct Docker path, kept on purpose. Routing it through Runtime Observe/Logs cannot reproduce today's server bundle byte for byte: its sections print the command header '$ docker compose ps -a' and '$ docker compose logs --no-color --tail 200 <svc>' with the raw output, a per-section timeout and a '(command failed: ...)' line, while dockerRuntime.Logs runs 'logs --tail N --no-color' with no header or failure line, and Observe returns ServiceState values, not the compose ps table. Per the byte-identical rule the server bundle stays as is; a k8s bundle would be its own rendering (calf, 164827d3a tip).

snail 2026-12-04: Owner approved the host-pod model (doc/design/k8s-host-pod.md, 715d7d799): the upgrader pod becomes statbus-upgrader, a small supervisor image running ./sb upgrade service from a checkout volume; db image back to the server's. Built under 0wf7wx (this task now depends on it). It answers S3.7 quiesce (sb install stops the upgrader via the supervisor) and removes the bridge first-install step. State: counted run 12/12 at 863a72af9 (tmp/k8s-counted-2011-summary.txt) and UI gate PASS were on the OLD pod model and must be re-run on the new one. Server ladder at 3c6a07122 FROM v2026.12.1: smoke PASS 47204907708, lxd-fleet PASS 47206786252, arcs 47206839999 never ran (fixture builds use master's workflows; branch db image needs extra build contexts). The new model removes that cause. Open: era-contradiction refusal loops to sb install (owner question not yet asked); support bundle stays a direct Docker path (byte-identical server output, check 10 note).

check 9: run.sh start_upgrade runs ./sb upgrade apply <full sha> in the statbus-upgrader pod (or K8S_GATE_START=ui), which registers and schedules the public.upgrade row as on a server; gates 12/12 at 45c2029e on argo and flux 2026-12-05 used it (tmp/k8s-gate/summary-{argo,flux}.txt).

2026-12-17 8552fb07f: gate-fixtures versions the failing migration at fixture time; the fixed 20261202235000 fell below the daemon floor after the master merge and wedged the rollback (k7ajs4).

check 6: cli/internal/k8s at ab270737 holds no upgrade sequence: its files are exec.go (Kube.Exec), gitops.go (ArgoCD/Flux Refresh/Applied/Unstick), grant.go, kube.go (API client), maintenance.go (ConfigMap switch), render.go, site.go (seal/apply/site-repo values), runtime.go (GitRuntime, the upgrade.Runtime implementation) and upgrade.go (the site configuration struct plus setRunning/waitRunning/commit helpers GitRuntime calls). Every step order lives in cli/internal/upgrade (sb upgrade service), proven by the gates driving it (check 5). Checked by snail 2026-12-17 23:32.

check 6: cli/internal/k8s at ab270737 holds no upgrade sequence: its files are exec.go (Kube.Exec), gitops.go (ArgoCD/Flux Refresh/Applied/Unstick), grant.go, kube.go (API client), maintenance.go (ConfigMap switch), render.go, site.go (seal/apply/site-repo values), runtime.go (GitRuntime, the upgrade.Runtime implementation) and upgrade.go (the site configuration struct plus setRunning/waitRunning/commit helpers GitRuntime calls). Every step order lives in cli/internal/upgrade (sb upgrade service), proven by the gates driving it (check 5). Checked by snail 2026-12-17 23:32.

check 6: cli/internal/k8s at ab270737 holds no upgrade sequence: its files are exec.go (Kube.Exec), gitops.go (ArgoCD/Flux Refresh/Applied/Unstick), grant.go, kube.go (API client), maintenance.go (ConfigMap switch), render.go, site.go (seal/apply/site-repo values), runtime.go (GitRuntime, the upgrade.Runtime implementation) and upgrade.go (the site configuration struct plus setRunning/waitRunning/commit helpers GitRuntime calls). Every step order lives in cli/internal/upgrade (sb upgrade service), proven by the gates driving it (check 5). Checked by snail 2026-12-17 23:32.

Evidence for check 6 (to tick once the task is takeable; blocked by 0wf7wx): cli/internal/k8s at ab270737 holds no upgrade sequence: its files are exec.go (Kube.Exec), gitops.go (ArgoCD/Flux Refresh/Applied/Unstick), grant.go, kube.go (API client), maintenance.go (ConfigMap switch), render.go, site.go (seal/apply/site-repo values), runtime.go (GitRuntime, the upgrade.Runtime implementation) and upgrade.go (the site configuration struct plus setRunning/waitRunning/commit helpers GitRuntime calls). Every step order lives in cli/internal/upgrade (sb upgrade service), proven by the gates driving it (check 5). Checked by snail 2026-12-17 23:32.

Check 7 evidence 2026-12-18 (snail; tick when c1b7dx is takeable, blocked by 0wf7wx): new gate install-repairs-rollback (test/k8s run.sh, 1cafe869d; selftest incl. red fake install-no-repair). On argo and flux, each a site from nothing at ab270737, failing fixture 3128e717: the upgrader parked in the rollback's snapshot restore, the operator ran ./sb install in the statbus-upgrader pod; install stopped the parked upgrader (supervisor: Main process exited, code=killed), printed 'Repairing upgrade 1 to 3128e717 (new-sb-upgrading)', finished the rollback and exited 75 (finished rollback); row rolled_back, runs ab270737, checkout and ./sb at ab270737, data as before, maintenance off, site 200, upgrader active. PASS argo 00:12:14, flux 00:10:07. Logs tmp/k8s-gate/{argo,flux}-install-repairs-rollback-3128e717.log. Seen on the way: the unit install restarts right before its exit 75 (pzrav8) met install's own advisory lock once ('another upgrader is already running'), and the supervisor restarted it, the server's order too.

Check 10 evidence (bf63e7ac5): the last service-side docker reads outside Runtime, the support bundle's compose ps/logs, are now Runtime.ServiceSections (Docker unchanged, Kubernetes: pods + last 200 log lines; TestGitRuntimeServiceSectionsReadPods, bundle tests green). Every docker command in cli/internal/upgrade now runs in a dockerRuntime method (allowlist in compose_authority_types_test.go pins each by function); image identity, rendered images, ImageReferenceID, Snapshot/RestoreData already went through Runtime. go test ./... green. Box proof of sb support gather in the pod pending with the next box run. Tick when 0wf7wx unblocks.

x

Box check of the bundle in the pod (flux, 01:09, site at 7b1f2732): sb support gather wrote the pod section right (db/rest/app/worker/proxy Running ready, images) but every log section was 'HTTP 403 ... pods/log forbidden': the Role never granted pods/log, so GitRuntime.Logs (bundle, migration OOM classifier, rollback diagnostics) could not read any log in the pod. Fixed in 277106abb (Role: get pods/log); happy-upgrade now runs sb support gather and checks its db section holds lines of kubectl logs db-0 (selftest fake bundle-no-logs red). Box green at 277106ab pending.

2026-12-18 box proof at 7ba3a9f2 (scripts 0d9b765d), all 9 gates PASS on argo and flux (test/k8s/README.md). Check 10 (support bundle through the Runtime): happy-upgrade runs sb support gather in the pod and finds lines of kubectl logs db-0 in the bundle's db section (bundle_has_db_log, after the pods/log grant 277106abb) and the supervisor's upgrader journal in its 'automatic update service logs' section (7ba3a9f2, bundle_has_journal, ap7ydw). Check 7: install-repairs-rollback 7ba3a9f2->fa5d0ee0 PASS on flux 03:45 and argo 03:55. Check 2 (server ladder) is not green at the tip: 2 master harness defects (see 0wf7wx note), routed to hibiscus.

check 2 evidence (can't tick: blocked by 3rpv14): the full server ladder at the branch tip 99fdbf979, FROM v2026.12.1, all success. Images 50232936678, smoke 50233487116, lxd-fleet 50235559549, all arcs 50235562976. With the box gates (checks 7 and 10, noted above), all of c1b7dx's open checks now have evidence.

check 2: Full server ladder at the branch tip 99fdbf979, FROM v2026.12.1, all success: Images 50232936678, smoke 50233487116, lxd-fleet 50235559549 (install-recovery scenarios), all arcs 50235562976 (43 jobs).

check 7: install-repairs-rollback 7ba3a9f2->fa5d0ee0 PASS on flux 03:45 and argo 03:55 (2026-12-18, scripts 0d9b765d, each on a site from nothing): ./sb install in the upgrader pod finished the interrupted rollback. Also drifted-role-password PASS on both (install repairs authenticator's password).

check 10: The service reaches the platform only through Runtime: the support bundle moved there last (bf63e7ac5 ServiceSections, 7ba3a9f20 the journal), and compose_authority_types_test pins every docker/journalctl call to a Runtime method. Box proof at 7ba3a9f2 on argo and flux: all 9 gates PASS. happy-upgrade's bundle in the pod holds kubectl logs db-0 lines and the supervisor's upgrader journal.


check 2: Full server ladder at the branch tip 99fdbf979, FROM v2026.12.1, all success: Images 50232936678, smoke 50233487116, lxd-fleet 50235559549 (install-recovery scenarios), all arcs 50235562976 (43 jobs).
check 7: install-repairs-rollback 7ba3a9f2->fa5d0ee0 PASS on flux 03:45 and argo 03:55 (2026-12-18, scripts 0d9b765d, each on a site from nothing): ./sb install in the upgrader pod finished the interrupted rollback. Also drifted-role-password PASS on both (install repairs authenticator's password).
check 10: The service reaches the platform only through Runtime: the support bundle moved there last (bf63e7ac5 ServiceSections, 7ba3a9f20 the journal), and compose_authority_types_test pins every docker/journalctl call to a Runtime method. Box proof at 7ba3a9f2 on argo and flux: all 9 gates PASS. happy-upgrade's bundle in the pod holds kubectl logs db-0 lines and the supervisor's upgrader journal.
Reflection (open, 2026-12-18, snail): nothing: the evidence was in place. The only block was the dependency on its own epic, removed with hibiscus's go.
## History
- 2026-12-18T01:48 todo -> doing/active (take)
- 2026-12-18T01:48 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-18T01:48 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T01:48 doing/review -> done (done); was doing_since: 2026-12-18T01:48; review_by: hibiscus; review_since: 2026-12-18T01:48
