---
id: af1ykw
title: "Runtime contract suite: one table through dockerRuntime and GitRuntime"
state: "doing"
type: feature
priority: "high"
assignee: ["jcode"]
labels: []
rank: "zzzzzzzzzzzs"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T17:37"
stage: "review"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","ladybug"]
review_by: "hibiscus"
review_since: "2026-12-21T17:52"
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
## History
- 2026-12-21T17:37 todo -> doing/active (take)
- 2026-12-21T17:52 doing/active -> doing/review (review: ladybug ticked the last own check)
- 2026-12-21T17:52 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
