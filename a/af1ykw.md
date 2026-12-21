---
id: af1ykw
title: "Runtime contract suite: one table through dockerRuntime and GitRuntime"
state: "doing"
type: feature
priority: "high"
assignee: ["ladybug"]
labels: []
rank: "zzzzzzzzzzzs"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T17:37"
stage: "active"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["jcode","ladybug"]
---

## Goal
One table of Desired and ObserveQuery cases runs through both runtimes, so a change in meaning on either side fails a test.

## Purpose
owl's review 2026-12-21: each runtime has its own tests; nothing fails when the server's and Kubernetes's runtimes drift in meaning.

## Principle
Kubernetes mirrors the server: the server's runtime defines the meaning, the pod's must match it. Recorded argv for Docker, a fake API server for Kubernetes; no boxes.

## Details
cli/internal/upgrade/runtime.go (interface), dockerRuntime in upgrade, GitRuntime in cli/internal/k8s/runtime.go. Desired.Docker (step 3) is the remaining place where the interface knows an implementation.

## Depends on

## Acceptance
- [ ] A shared test table runs against both runtimes and passes; a deliberate drift in one runtime makes it fail (shown red once)

## Notes


## History
- 2026-12-21T17:37 todo -> doing/active (take)
