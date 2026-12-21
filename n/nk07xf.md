---
id: nk07xf
title: "Supervisor loads a unit file with keys it does not know"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzh"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T13:57"
stage: "review"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["dove","hibiscus"]
review_by: "hibiscus"
review_since: "2026-12-21T13:59"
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
- [x] Unit test: ops/statbus-upgrader.service plus an unknown key loads through supervisor, the key journaled (red before, green after)

## Notes


check 1: TestUnitFileWithAnUnknownKeyLoads: ops/statbus-upgrader.service + ProtectSystem=strict through Manager.parse; red refused (tmp/nk07xf-red.log), green loads and journals '[Service] ProtectSystem' (tmp/nk07xf-green.log); supervisor pkg ok; commit 70bc05ac3
snail: unknown sections too, 7c8bc5258 (owl's residual); red/green tmp/nk07xf-section-{red,green}.log.
## History
- 2026-12-21T13:57 todo -> doing/active (take)
- 2026-12-21T13:59 doing/active -> doing/review (review: dove ticked the last own check)
- 2026-12-21T13:59 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T18:25 handed to hibiscus: dove's session ended (closed 2026-12-21 14:00)
