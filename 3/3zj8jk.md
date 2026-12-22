---
id: 3zj8jk
title: "Runtime step 3: Desired says what, not how (collapse Desired.Docker)"
state: todo
type: feature
priority: "high"
assignee: []
labels: []
rank: "zzzzzzzzzzzt"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
---

## Goal
The shared upgrade code asks the runtime for upgrade steps in runtime-neutral terms; each runtime keeps its own runner details, so none is Docker's.

## Purpose
The interface still knows one implementation: 11 server call sites fill Desired.Docker with runner choices kept byte-identical in step 2 (c1b7dx). owl's review 2026-12-21 named it the largest remaining leak.

## Principle
Minimal intrusion on the server: same docker argv at every site, proven by recorded-argv tests; log and error texts change only where a test names the new text. Do af1ykw (contract suite) first as the safety net. Clean ship, no compat path.

## Details
Today (cli/internal/upgrade/runtime.go:228-265, exec.go:1691-1810, service.go 5256,10001,10811,10936,11207,11232,11528,13194, exec.go 415,1416,1522) dockerApply holds: Mode (5 runners: output, log, log+stderr tail, timeout-only, unprepared resume), File/Label/Bump (progress streaming), RunnerName (name in timeout text), NoBuild/NoDeps, CommitShort (pull one commit's tags), StartProxyContainer (docker start the existing proxy by ID). Proposed: (1) Progress{Log, Label, Bump} becomes a Desired field both runtimes honour (the pod can stream rollout events too). (2) CommitShort becomes Desired.PullVersion, the version whose images to fetch. (3) NoDeps becomes Desired.OnlyListed (start exactly Start, not its dependencies), which Kubernetes already does; NoBuild moves inside dockerRuntime per site, keeping today's argv (two up sites run without --no-build: service.go:13193, exec.go:1416). (4) StartProxyContainer folds into Recreate=false (resume existing containers), dockerRuntime choosing docker start by ID. (5) Mode and RunnerName go: one runner that streams to Progress when set and keeps the stderr tail, else returns combined output; the timeout text names the command it ran. Risk: these sites are the rollback, recovery and park paths; error and log texts are read by arcs and humans. Alternative (owl, architect): no Desired at all, one Runtime method per upgrade step (see Notes); the owner chooses in check 5.

## Depends on
- af1ykw
## Acceptance
- [ ] The shared upgrade code has no Docker field: dockerApply and dockerRunMode are gone
- [ ] Every server call site's docker argv is unchanged, each proven by a driven or named test that asserts its exact docker line (the parked-successor pattern: the flow's own test over the docker log shim); no site closes this check as 'read'. Three named proofs are livedb-only (5255 TestInlineInterruptedReconciliation, 14500 TestRestoreReattemptSecondActorCannotRestoreAgain, 11527 TestApplyNewSbUpgradingStartsServingTierAfterMigrations): a plain go test does not compile them, so each step commit touching those sites records a local ./dev.sh test-livedb run (log in tmp/) in its red/green
- [ ] af1ykw's contract table passes on both runtimes with the agreed Runtime API
- [ ] Server ladder green (smoke, fleet, arcs), the k8s gate set green on argo and flux, and a pg-tests run (which runs ./dev.sh test-livedb) green, all at the final tip
- [ ] [Owner] The Runtime API is approved and recorded in Notes before any step commit: owl's eight step methods (Desired removed) or the neutral-fields cut (Desired kept, Docker field gone)
- [ ] [Owner] Each of the four af1ykw drifts has a decision in Notes that sets its step's design

## Notes

snail: to verify first: proposal (3) says NoBuild is always true on a server, but service.go:10811 passes NoBuild/NoDeps only when recreated; read why before folding them.

Owner 2026-12-21 22:34: to discuss with the architect; not sure he agrees with snail's recommendation (after landing, af1ykw first).

Owner 2026-12-21 22:36: do it right the first time: this lands with Kubernetes, not after. af1ykw first; design to be agreed with the architect.

hibiscus 22:40 (read, not run): NoBuild matters only for up (startExisting never takes it). Two up sites run without --no-build today: abortFailedPreBackupStop (Recreate, dockerRunWithTimeout, service.go ~13194) and EnsureDBUpWithin (Recreate, dockerRunOutput, exec.go ~1416). Folding NoBuild=always changes their argv; the design must either keep them or accept that change on purpose with a test.

owl (architect) 22:40, proposal not decision: no Desired. One Runtime method per upgrade step, matching the grain of the rest of Runtime (QuiesceClients, SnapshotData, ...). The 20 Apply calls ask for 8 steps: 1 stop clients (service.go:9046,14110); 2 stop db (9056); 3 stop all + verify before restore (14500,14623); 4 fetch the version's images (11207, exec.go:415); 5 start db at the checkout's version (11231,10935, exec.go:1416); 6 start serving tier at the checkout's version (5255,10000,10810 recreated,11527,13193, exec.go:2548); 7 resume existing serving containers (9793,9886,10810 not recreated); 8 resume existing db and its route (exec.go:1522). Each takes ctx, progress log (nil ok) and what truly varies; dockerRuntime's body is today's command verbatim; GitRuntime's is the commit and the wait. Desired, dockerApply, dockerRunMode, applyWithProgress, applyError stages go. Per-site differences (13193, exec.go:1416 without --no-build) kept verbatim; unification filed separately. Order: agree names/signatures; af1ykw keyed by step; one commit per step with recorded-argv red/green; ladder + gates at the end. snail agrees. ladybug redirected to key af1ykw by step.

af1ykw (87f2b30e8) names four drifts, none fixed: (1) step 8 exec.go:1522: only Docker.StartProxyContainer names the proxy, so Git starts db alone; the step method must name the proxy. (2) exec.go:415: Git ignores CommitShort (step 4 on k8s is the image check, by design?). (3) KilledForMemory StartedAt: server gives the current start, Git the killed run's, so on k8s the 'restarted during migration' note never fires. (4) empty maintenance note: server refuses, Git writes a default; no caller passes one. Decide each in the step design.

owl 22:55 on the drifts: (a) step 8 'resume the database and its route': GitRuntime brings the proxy too, fixed in the step commit. (b) step 4 exec.go:415: the step takes the version on both runtimes; first check on a server whether CommitShort can differ from the checkout's version there, then name it. (c) KilledForMemory StartedAt: own ticket xnyajz. (d) empty maintenance note: server's meaning (refuse). FailureStage export goes with applyError when steps return their own errors.

af1ykw 75ae81be6: 9 sites are 'read' only (executeUpgrade 9046/9056, applyNewSbUpgrading 11207x2/11231/11527, rollback 14623, ReattemptRestore 14500, completeInProgressUpgrade 5255). Check 2 holds only when each step commit turns its read sites into driven or named proofs.

cfd95382d: 9046+9056 SiteProof=TestExecuteUpgradePreBackupStopsClientsThenDatabase (new, drives claimed executeUpgrade over docker log shim to the db-stop abort; asserts "compose stop app worker rest" then "compose stop db"; real argv matches cases). 5255 SiteProof=TestInlineInterruptedReconciliation (HealthyCompletion now asserts "compose up -d --no-build app worker rest proxy"; shim already exit-99s any other argv). Red tmp/test-3zj8jk-upgrade-sites-red.log (9046, 5255 fail 'does not assert'; 9056 passed red because the wrapper's case label quotes "compose stop db - checker weakness). Green tmp/test-3zj8jk-upgrade-sites-green.log, go vet clean. Caveat: TestInlineInterruptedReconciliation needs an owned live DB, not run here; its new runtime assertion is unexecuted. Flagless test rejected: Behind path never reaches 5255.

rat fba29fc3f: SiteProof set by named shim-log tests asserting exact docker lines: 11207 (TestApplyNewSbUpgradingPullsThenStartsDatabase; unpublished case TestApplyNewSbUpgradingUnpublishedImagesFailAtPull), 11231 (TestApplyNewSbUpgradingPullsThenStartsDatabase), 14623 (TestRollbackStopsEverythingAndVerifiesBeforeRestore), 14500 (livedb TestRestoreReattemptSecondActorCannotRestoreAgain, assertion added; not run locally, no local db; CI test-livedb runs it). Real argv matched every case. Red tmp/test-3zj8jk-rollback-sites-red.log (missing test / missing line), green tmp/test-3zj8jk-rollback-sites-green.log; go vet (with and without livedb tag) clean. 11527 (step-11 serving start) left read: reaching it needs reconnect, queryConn and migrate on a live database; needs a livedb flow test.

rat 71e66e3ba: 11527 SiteProof = TestApplyNewSbUpgradingStartsServingTierAfterMigrations (livedb, live_step11_serving_start_test.go): drives applyNewSbUpgrading through real reconnect, backup_path write and quiesce on the live db, with docker and ./sb shimmed; the serving start fails so the flow ends as a forward retry; asserts 'compose up -d --no-build app worker rest proxy' in the shim log. Red tmp/test-3zj8jk-11527-red.log, green tmp/test-3zj8jk-11527-green.log; go vet with and without -tags livedb clean. Not run locally (no local db); first execution is CI ./dev.sh test-livedb, so watch pg-tests on 71e66e3ba.

Baseline for check 2 at cb38b22ac: no SiteProof is 'read'; every Apply site is driven or named by a test asserting its exact docker line (cfd95382d pig: 9046/9056 TestExecuteUpgradePreBackupStopsClientsThenDatabase, 5255 TestInlineInterruptedReconciliation; fba29fc3f/71e66e3ba rat: 11207/11231 TestApplyNewSbUpgrading*, 14623 TestRollbackStopsEverythingAndVerifiesBeforeRestore, 14500 TestRestoreReattemptSecondActorCannotRestoreAgain, 11527 TestApplyNewSbUpgradingStartsServingTierAfterMigrations; d391c4ff7 makes the contract check require the line in a named test's body). The three livedb proofs were run locally on a fresh slot-c seed (pg-tests does not run on this branch): 5255 and 14500 pass; 11527 failed first (its ./sb stand-in gave no pending count, so the flow never reached the start), fixed in cb38b22ac, now passes (tmp/test-3zj8jk-livedb-sites.log red, tmp/test-3zj8jk-11527-livedb.log green). Check 2 stays open: it is met when each step commit keeps these passing.

owl 2026-12-21, from the owner in chat: he questioned the grain of Apply/Desired himself (a run-through of logical steps, details per platform) and agreed the step names. Names agreed: StopClients, StopDatabase, StopAllForRestore, FetchImages, ConvergeAndStartDatabase, ConvergeAndStartServing, ResumeServing, ResumeDatabaseAndRoute. 'ConvergeAndStart' not 'Start' or 'UpgradeAndStart': the step makes what runs match the checkout in either direction (forward 11527, 5255; back to source 10810; park tree 10000; same version 13193, exec.go:2548), and converge is the code's own word. Resume runs the existing containers untouched, after their era is proved. Not yet agreed: the signatures, and where the per-site flag differences inside the two ConvergeAndStart steps live (--no-build, --no-deps, runner); owl drafts that for the owner. Check 5 stays for the owner to tick; check 6 (the four drifts) is still open.

owl 2026-12-21, owner's final names (supersedes the ConvergeAndStart/Resume note above): StopClients, StopDatabase, StopAllForRestore, FetchImages, StartConvergedDatabase, StartConvergedServing, StartExistingServing, StartExistingDatabaseAndRoute. Verb first, parallel shape. StartConverged: what differs from the checkout is replaced, then it runs (either direction). StartExisting: the containers that exist run untouched, after their era is proved ('existing' is the callers' own word: startExistingTargetServingTier, startExistingSourceServingTier). Still for the owner: signatures and the two options proposed for StartConverged (OnlyThese = today's --no-deps; MayBuild = today's absence of --no-build at service.go:13193, exec.go:1416, 2548), and runner chosen by the presence of the progress log. Check 5 is his to tick.

owl 2026-12-21, owner's decisions in chat on the StartConverged options: (1) No MayBuild. A deployment installs built versions (CI builds images for every master commit); the upgrader never builds. So the interface says nothing about building and dockerRuntime always passes --no-build. That changes the docker argv at two server sites that lack it today: exec.go:1416 (EnsureDBUp, every upgrader boot, 'up -d db') and service.go:13193 (abortFailedPreBackupStop); exec.go:2548 is reached only from the pod's install. Do it as its own small commit BEFORE the step commits, with a test naming the change, so the step commits stay argv-neutral; the contract table's three no-flag rows change in that commit. To check in it: a development box (channel local) whose checkout's db image is not built yet now gets 'image missing' at upgrader boot instead of a silent build from postgres/Dockerfile (db, proxy, app and worker all carry a build section); the message should say how to build. (2) The other option is named NoDeps, Compose's own word, not OnlyThese: touch exactly the listed services, not what they depend on (rollback and park: 10000, 10810, 10935, so the restored database is not recreated as a side effect); Kubernetes always behaves so. (3) The runner is chosen by the presence of the progress log; wording changes at 11231 and 13193 are named in tests. Check 5 stays the owner's to tick.

owl 2026-12-21, proposed signatures for check 5 (names and options as the owner decided; this text is the proposal he ticks):
  StopClients(ctx, verifyWithin time.Duration) error   // app, worker, rest stop; verifyWithin 0 = the server does not wait (9046), >0 = observed stopped within it (14110); Kubernetes always waits for no pod
  StopDatabase(ctx) error                               // 9056
  StopAllForRestore(ctx, verifyWithin time.Duration) error   // app, worker, rest, db stop and are observed stopped (14500, 14623)
  FetchImages(ctx, version string, progress *ProgressLog) error   // 11207 (the checkout version), exec.go:415 (a commit); Kubernetes: every image of version is published in the site registry
  StartConvergedDatabase(ctx, opt StartOptions, progress *ProgressLog) error   // 11231, 10935 (NoDeps), exec.go:1416
  StartConvergedServing(ctx, services []string, opt StartOptions, progress *ProgressLog) error   // 5255, 11527, 10000 and 10810 (NoDeps), 13193 (the services just stopped), exec.go:2548
  StartExistingServing(ctx, timeout time.Duration, progress *ProgressLog) error   // 9793, 9886, 10810
  StartExistingDatabaseAndRoute(ctx) error              // exec.go:1522; the proxyContainerMissing question moves inside dockerRuntime
  type StartOptions struct { NoDeps bool; Timeout, HealthyWithin time.Duration }
Errors: one *StepError{Err error; Output string; Unverified bool} replaces applyError and its stages: Output is what the failed command printed (callers classify ENOSPC from it), Unverified marks "stopped but not observed stopped" (ReattemptRestore tells the two apart at 14500). FailureStage, Desired, dockerApply, dockerRunMode, applyWithProgress, applyNotBuilt go. progress nil = no log: the runner returns combined output; non-nil = streamed to the log with the stderr tail kept. No option speaks of building. One commit per step; each keeps its sites docker lines, proven by the contract table and the named or driven site proofs.

Owner 2026-12-22, drift (a) decided: yes. StartExistingDatabaseAndRoute means 'the existing database runs and the upgrader can reach it'. Server: start db and the proxy container that carries the route. Kubernetes: start db only; the route is the db Service, always present, so the name's promise is met implicitly. The contract case keeps WantGit {db} with a Differs that says this. In the step commit, proxyContainerMissing moves into dockerRuntime's method.
