---
id: pr4hvr
title: "Fleet guests can fall below the install's disk floor mid-run"
state: "done"
type: feature
priority: ""
assignee: ["macaque"]
labels: []
group: ""
rank: "zzzzzzzzzzz8"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_b"
done_at: "2026-12-03T07:45"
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
- [x] A fleet run alongside an arc run on the same candidate completes with no scenario failing on the install's disk floor
- [x] When the pool cannot give a new guest the floor, the slot waits or the run fails naming the pool's free space, before the guest's install starts

## Notes


df0450e6: ops/lxd-fleet/pool.sh holds pool name, floor, parser; slot claim (admission.sh, under host flock) waits with exit 3 'POOL WAIT: LXD pool statbus-test has N GiB free; a new guest needs M GiB' unless free >= 20 GiB floor + 4 GiB x (held slots + 1); unreadable pool refuses. up.sh sizes statbus-test 140 GiB (grows existing, refuses if host would keep <30 GiB). Red: tmp/pr4hvr-admission-red.log (HEAD admits third guest at 31 GiB). Green: tmp/pr4hvr-admission-green.log; 25/25 lxd selftests tmp/pr4hvr-lxd-selftests.log (statbus_b). Pool NOT grown yet: host busy (5y6670 chain). Check 1 needs a fleet+arc run after the grow.
landed df0450e on master 2026-12-03: lxd: slot acquire waits for pool room; statbus-test pool sized 140 GiB in up.sh…
Pool grown 06:32 via ops/lxd-fleet/up.sh at df0450e6 on idle host (0 running guests): statbus-test total 64424509440 -> 150323855360 bytes (60 -> 140 GiB), used 28.5 GB; host / 185G avail. Logs statbus_b/tmp/pr4hvr-up.log, pr4hvr-pool-{before,after}.log. Check 1 pending hibiscus's chain (arcs then fleet on df0450e6).
Live check running: arcs 47052921744 + fleet 47056484921 together on df0450e6, pool 140 GiB. First fleet 47052961538 never forked (stale-marker wait, whejy4).
check 1: Arcs 47052921744 (39/39) and fleet 47056484921 (29/29 PASS) ran together on df0450e6, pool 140 GiB; no scenario failed on the install's disk floor (no 'Only N GB free' in the artifact tmp/df0450e6-fleet/).
check 2: test/install-recovery tests: 'slot acquire waits for pool room and names the pool free GiB' fails at the parent (statbus_b/tmp/pr4hvr-admission-red.log) and passes at df0450e6 (pr4hvr-admission-green.log); the live runs on the 140 GiB pool never reached the wait.
Reflection (open, 2026-12-03, hibiscus): nothing: the 20 GB floor and pool sizing were clear once the live failure named 'Only 19 GB free'.
## History
- 2026-12-03T06:22 todo -> doing/active (take)
- 2026-12-03T07:45 doing/active -> done (done); was doing_since: 2026-12-03T06:22
