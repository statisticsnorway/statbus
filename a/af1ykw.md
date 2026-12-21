---
id: af1ykw
title: "Runtime contract suite: one table through dockerRuntime and GitRuntime"
state: "done"
type: feature
priority: "high"
assignee: ["jcode"]
labels: []
rank: "zzzzzzzzzzzs"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","ladybug"]
done_at: "2026-12-21T18:14"
---

## Goal
One table of Desired and ObserveQuery cases runs through both runtimes, so a change in meaning on either side fails a test.

## Purpose
owl's review 2026-12-21: each runtime has its own tests; nothing fails when the server's and Kubernetes's runtimes drift in meaning.

## Principle
Kubernetes mirrors the server: the server's runtime defines the meaning, the pod's must match it.

## Details
cli/internal/upgrade/runtime.go (interface), dockerRuntime in upgrade, GitRuntime in cli/internal/k8s/runtime.go. Desired.Docker (step 3) is the remaining place where the interface knows an implementation. Recorded argv for Docker, a fake API server for Kubernetes; no boxes.

## Depends on

## Acceptance
- [x] A shared test table runs against both runtimes and passes; a deliberate drift in one runtime makes it fail (shown red once)

## Notes


check 1: 87f2b30e8: runtimecontract table (8 Apply steps x 20 sites at 2259b731f, Observe, Logs, KilledForMemory, Snapshot/Restore, maintenance) passes through dockerRuntime (recorded argv) and GitRuntime (fake API); red by dropping --no-deps in composeUpArgs: tmp/af1ykw-red.log; green: tmp/af1ykw-green.log
Named differences for 3zj8jk: step 8 (exec.go:1522) proxy named only by Docker.StartProxyContainer, Git starts db alone; exec.go:415 CommitShort ignored by Git; KilledForMemory StartedAt differs (current start vs killed run's start); empty maintenance note refused on server, defaulted on Git.
owl review 22:55: (1) Site is a label, not a link: the suite pins Desired->argv, not call site->argv. Drive the small Service methods over the shim (pullImagesForCommitShort, EnsureDBUpWithin, startDatabaseAndItsProxy, StartServingServices, stopAndVerifyRecoveryClients, abortFailedPreBackupStop, startExistingTargetServingTier, startExistingSourceServingTier, convergeSourceDatabaseContainer); for sites inside executeUpgrade, applyNewSbUpgrading, rollback, ReattemptRestore name the existing test that records their argv or 'read'. Case.SiteProof: driven | <test> | read. (2) WantDocker/WantGit set requires Differs non-empty. Follow-up by a worker.
handed over from ladybug (claude-opus-4) to jcode (claude-opus-4): worker ended; owl's review follow-up
75ae81be6 (owl follow-up): Case.SiteProof on every Apply case. Driven (TestRuntimeContractSites calls the method; the Desired it passes to Apply runs over the contract docker shim and must give the table's DockerArgv): 14110 stopAndVerifyRecoveryClients, exec.go:415 pullImagesForCommitShort, 10935 convergeSourceDatabaseContainer, exec.go:1416 EnsureDBUpWithin, 13193 abortFailedPreBackupStop x2, exec.go:2548 StartServingServices, exec.go:1522 startDatabaseAndItsProxy, 9793/9886 park target/source starts (era proof over the park tests' shim, then the Desired is replayed over the contract shim). Named: 10000 TestParkedSuccessorConvergenceFailureIsNamedTerminalNoRetry; 10810 recreated TestStartSourceApplicationStackLegacyPreCaptureRecreatesWhenContainersAreAbsent; 10810 not recreated TestStartSourceApplicationStackStartsOnlyVerifiedSourceEraContainers (the test checks that each named test exists). Read: 9046, 9056 (executeUpgrade), 11207 x2, 11231, 11527 (applyNewSbUpgrading), 14623 (rollback), 14500 (ReattemptRestore), 5255 (completeInProgressUpgrade). TestCasesNameTheirDifferences: WantDocker/WantGit requires Differs; Site requires SiteProof. Red: StartServingServices without Recreate gives compose start, not up; observe health WantGit without Differs (tmp/af1ykw-links-red.log). Green: upgrade, runtimecontract, k8s (tmp/af1ykw-links-green.log). Local only. Not marked done: waiting for owl's re-review.
owl re-reviewed 75ae81be6: good (TestRuntimeContract* ok in upgrade, runtimecontract ok). The three named proofs each assert their case's docker line (checked: Parked... counts 'compose up -d --no-build --no-deps app worker rest proxy'; ...LegacyPreCaptureRecreatesWhenContainersAreAbsent asserts the same line; ...StartsOnlyVerifiedSourceEraContainers asserts 'compose start app worker rest proxy'). recover() comment added in 1f32d1414. The nine read sites are carried by 3zj8jk check 2, now worded so 'read' cannot close it.
## History
- 2026-12-21T17:37 todo -> doing/active (take)
- 2026-12-21T17:52 doing/active -> doing/review (review: ladybug ticked the last own check)
- 2026-12-21T17:52 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T18:14 doing/review -> done (done); was doing_since: 2026-12-21T17:37; review_by: hibiscus; review_since: 2026-12-21T17:52
