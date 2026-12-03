---
id: nbkp2s
title: "Commit-TO fork runs prune other commits' installed bases"
state: "done"
type: feature
priority: ""
assignee: ["kestrel"]
labels: []
group: ""
rank: "zzzzzzzzzzy1"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "pipeline-fixes"
worktree: "/Users/jhf/ssb/statbus_k"
done_at: "2026-12-03T14:34"
---

## Goal
A run whose TO is a commit removes no other candidate's s2-base checkpoints, as its own comment promises.

## Purpose
On 2026-12-03 tigress ran test/install-recovery/lxd/run-forks.sh --from v2026.12.2-rc.02 c202aa16b (commit TO) and the prune deleted s2-base-df0450e6-* bases of another commit, although the README and the code say commit runs never prune as superseded. A manual or branch run can so destroy checkpoints a concurrent ladder run on another commit needs.

## Principle
Pruning removes only bases superseded in release order (tags); a commit run never prunes; bases of commit runs are removed by the reaper with the box. Keep the pool-floor prune of STOPPED bases (4qk13k) only where release order applies.

## Details
See _lxd_prune_other_bases in test/install-recovery/lib/lxd-backend.sh (4qk13k added stopped other-commit base pruning for commit-pair runs) vs README.md line ~349 'Its bases are never pruned as superseded'. Evidence: tigress's run 07:54 UTC, log in statbus_b/tmp/mwrsva-lxd-green-cross.log; report to hibiscus 08:34.

## Depends on

## Acceptance
- [x] A selftest where a commit-TO run starts with another commit's stopped base present keeps that base, red before the fix and green after
- [x] An rc tag run still prunes superseded rc bases as before

## Notes


check 1: d094d989d: lxd-commit-base-prune-test, commit c0ffee00 run with stopped s2-base-a1876753/b6db22bc present selects and deletes none; red before fix (selected both), green after
check 2: same test: v2026.12.2-rc.02 run still deletes s2-base-v2026-12-1-rc-01 and stopped commit bases, log names them
landed d094d98 on master 2026-12-03: install-recovery: a commit-TO run prunes no other candidate's bases (nbkp2s)
## History
- 2026-12-03T14:33 todo -> doing/active (take with ey4h3k)
- 2026-12-03T14:34 doing/active -> done (done); was doing_since: 2026-12-03T14:33; doing_with: ey4h3k
