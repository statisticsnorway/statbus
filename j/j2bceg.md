---
id: j2bceg
title: "k8s test boxes: one box-changing job at a time (exclusive claim)"
state: "done"
type: feature
priority: ""
assignee: ["herb"]
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
model: "claude-opus-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["herb"]
done_at: "2026-12-20T18:55"
---

## Goal
Only one job changes a k8s test box at a time; a second is refused, naming the holder.

## Purpose
Two agents changing one box at once undo each other's work and make failures unexplainable (possible cause of h1dzn7)

## Principle
One claim per box on the box itself; a gate set's site-ups run under its claim; minimal change to the scripts

## Details
Box-changing jobs: site-up, gates.sh, gate-mirror, k8s-box up/rebuild/down. ops/k8s/box-claim.sh runs on the box: mkdir-atomic /root/k8s-claim; the claim also writes /root/k8s-active/JOB, so ops/k8s-box.sh reap does not delete a claimed box; a claim older than 8 h is taken over by the next claimant. ops/k8s-box.sh claim|unclaim; K8S_BOX_CLAIM passes a parent's claim. gate-site.sh (bat's) runs under gates.sh's claim.

## Depends on

## Acceptance
- [x] Two site-ups at once on one box both proceed before the change and the second refuses after it (tmp/claim-box-{red,green}.log)
- [x] test/k8s/box-claim-test.sh fails before and passes after (tmp/claim-unit-{red,green}.log)

## Notes

check 1: eae1076b. On a fresh manual box: before, two site-ups started 1 s apart both proceeded to their first step (tmp/claim-box-red.log); after, the second refused: "REFUSE: the box is claimed by job 'site-up-manual-57612'" exit 43 (tmp/claim-box-green.log). Also up refused under another job's claim, exit 43 (tmp/claim-up-refused.log).

check 2: eae1076b: red tmp/claim-unit-red.log (6 failed, no box-claim.sh), green tmp/claim-unit-green.log (8 ok: four at once one wins, re-entrant, refusal names holder, only holder unclaims, stale takeover)

check 1: eae1076b. On a fresh manual box: before, two site-ups started 1 s apart both proceeded (tmp/claim-box-red.log); after, the second refused naming 'site-up-manual-57612', exit 43 (tmp/claim-box-green.log); up refused under another claim (tmp/claim-up-refused.log). Box deleted.

check 2: eae1076b: red tmp/claim-unit-red.log, green tmp/claim-unit-green.log (8 ok)

Review fix 0bc08ae0: rebuild claims the rebuilt box again right after wait_for_ssh under the same job. Manual box: before, a second job's claim during rebuild succeeded (tmp/claim-rebuild-red.log, exit 0); after, refused naming k8s-box-rebuild-83983, exit 43 (tmp/claim-rebuild-green.log). Box deleted.


Reflection (open, 2026-12-20, herb): nothing misled me; the unit test could not see a claim lost to a disk wipe, which the reviewer caught
## History
- 2026-12-20T18:55 todo -> doing/active (take)
- 2026-12-20T18:55 doing/active -> done (done); was doing_since: 2026-12-20T18:55
