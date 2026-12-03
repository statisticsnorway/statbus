---
id: pr4hvr
title: "Fleet guests can fall below the install's disk floor mid-run"
state: "doing"
type: feature
priority: ""
assignee: ["macaque"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T06:22"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_b"
---

## Goal
Every LXD fleet or arc guest keeps the install's 20 GB free on /var/lib/docker for its whole install.

## Purpose
Commit-pair fleet 47045870960 (2026-12-03 06:12) failed 5-install-interrupted-first-run with 'Only 19 GB free on /var/lib/docker' although its fork started with POOL_FREE_GIB=31: concurrent forks plus a concurrent arc run's guests shared the 60 GiB statbus-test pool. The product was not exercised.

## Principle
Size or gate the shared pool so a guest's floor holds for the whole run; never lower the install's floor to fit the harness. Fail fast with the pool's free space when the floor cannot be met.

## Details
Pool statbus-test is a 60 GiB btrfs loop on root@135.181.102.178, whose / has about 171 GB free. 4qk13k checks the floor once before forking and logs POOL_FREE_GIB per fork at slot acquire (6979e840); that does not cover space used by sibling forks or a concurrent arc run after the check. Options: grow the pool, or have slot acquire wait or refuse until the pool has the floor plus a margin per running guest. Artifact: statbus_test/tmp/5y6670-fleet-47045870960/.

## Depends on

## Acceptance
- [ ] A fleet run alongside an arc run on the same candidate completes with no scenario failing on the install's disk floor
- [ ] When the pool cannot give a new guest the floor, the slot waits or the run fails naming the pool's free space, before the guest's install starts

## Notes


## History
- 2026-12-03T06:22 todo -> doing/active (take)
