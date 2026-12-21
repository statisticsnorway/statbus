---
id: nk07xf
title: "Supervisor loads a unit file with keys it does not know"
state: "doing"
type: feature
priority: ""
assignee: ["dove"]
labels: []
rank: "zzzzzzzzzzzw"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T13:57"
stage: "active"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["dove"]
---

## Goal
A release that adds a systemd directive to ops/statbus-upgrader.service still upgrades every Kubernetes site.

## Purpose
owl's review 2026-12-21, tmp/k8s-review-findings.md finding 4: the pod's supervisor refuses unknown unit keys while systemd ignores them, so a new server directive fails the pod's fixup and skips SettleUpgrader.

## Principle
Behave as systemd does: journal the unknown key and carry on. The server's unit file is tested through the supervisor in the server suite.

## Details
cli/internal/supervisor/unit.go:247, manager.go:317-338, upgrade/service.go:11752.

## Depends on

## Acceptance
- [ ] Unit test: ops/statbus-upgrader.service plus an unknown key loads through supervisor, the key journaled (red before, green after)

## Notes


## History
- 2026-12-21T13:57 todo -> doing/active (take)
