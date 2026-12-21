---
id: de6cs7
title: "Two ladder runs on one commit race to build the same LXD base"
state: "done"
type: feature
priority: ""
assignee: ["chick"]
labels: []
rank: "zzzzzzzzzzzu"
created: 2026-12-20
updated: 2026-12-20
model: "claude-opus-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
held_by: ["chick"]
done_at: "2026-12-20T20:06"
---

## Goal
Smoke, fleet and arcs dispatched together on one commit share each candidate base: one builds it, the others wait and reuse it.

## Purpose
snail's smoke 50693206491 at 81938928d refused 'unsnapshotted base ... exists' because the fault fleet (group lxd-fork-fleet) was building it; a cancelled run then left a half-built base that blocks the next try.

## Principle
Give _lxd_build_base_for_candidate the claim, wait and reclaim protocol arc A and demo bases already use (lxc copy/launch with user.statbus.builder, host-locked reclaim when the builder's marker is gone); no workflow-wide lock that would serialize faults and arcs.

## Details
test/install-recovery/lib/lxd-backend.sh:607 refuses an existing base without a checkpoint. lxd_demo_ensure (~line 812) and the arc A path (~1128, _lxd_arc_a_reclaim_script under /root/fleet-run.lock) already claim with a builder key, wait for the checkpoint, and reclaim only a base whose builder marker is gone. 2026-12-20 23:13 on statbus-lxd-fleet: fleet 50693210040 built s2-base-81938928-hardened-nothing-installed (checkpoint 23:15), smoke refused at 23:13:51; the fleet's cancel left s2-base-81938928-installed-v2026-09-0-standalone running with no checkpoint (hibiscus deleted it under the lock).

## Depends on

## Acceptance
- [x] A harness self-test runs two base builds of one candidate at once: one builds, the other waits and reuses the checkpoint, red on the current refusal
- [x] A half-built base whose builder marker is gone is reclaimed and rebuilt, shown by the same self-test
- [x] Smoke and fleet dispatched together on one commit both pass on the real fleet host

## Notes


landed a3d091d on master 2026-12-20: fix(harness): candidate base builds claim, wait and reclaim like arc A, so smoke…
check 1: tests/lxd-candidate-base-claim-test.sh: second concurrent job REFUSEd 'unsnapshotted base' before fix (tmp/test-de6cs7-red.log), waits and reuses after; setup ran once. a3d091d07, Harness Selftest 50694426347 success
check 2: same test: base with builder=job-dead (no marker) reclaimed under fleet-run.lock and rebuilt (red before, green after); live builder's base kept within budget. Harness Selftest 50694426347
Check 3 needs a paid smoke+fleet dispatch on one commit; awaiting hibiscus go-ahead.

hibiscus review of a3d091d07: run-smoke.sh holds MARKER_ID but does not export LXD_MARKER_ID, so smoke's base claim uses builder=manual-<stage> with no /root/fleet-active entry; a fleet job waiting on the same base would reclaim (delete) it mid-build. Paid check 3 held until chick exports the marker, makes a claim without a held marker fail loud, and covers it in the self-test (red/green).
landed 1b9b5dc on master 2026-12-20: fix(harness): smoke and run-arcs export their held marker as builder; a…
landed c3b5875 on master 2026-12-20: test(harness): the staging-path probe builds as a job holding its marker…
check 3: Smoke 50701194728 and LXD Fork Fleet 50701198124 dispatched together 00:29 UTC on c3b587514 (from v2026.12.1), both success. Smoke launched s2-base-c3b58751-hardened-nothing-installed at 00:31 with builder=its marker; fleet logged 00:32:41 'hardened-nothing-installed/checkpoint published by another job, reusing it', then copied it for its installed bases. No REFUSE.
Reflection (open, 2026-12-20, hibiscus): nothing: the ticket's principle (reuse arc A's claim/wait/reclaim, no workflow-wide lock) guided the fix; the review found the one gap (an unheld builder name), now refused.
## History
- 2026-12-20T18:22 todo -> doing/active (take)
- 2026-12-20T20:05 doing/active -> doing/review (review: chick ticked the last own check)
- 2026-12-20T20:06 review 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-20T20:06 review 1 acknowledged by hibiscus
- 2026-12-20T20:06 answered review, by hibiscus, for chick (doing/review -> doing/active):
  > review by hibiscus
  looks right
- 2026-12-20T20:06 answer 1 not delivered to chick: chick's jcode session session_chick_1795524302152_79a57dbe54dffe37 is closed; chick's session session_chick_1797808929562_e0782209efec73fd in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-20T20:06 doing/active -> done (done); was doing_since: 2026-12-20T18:22
