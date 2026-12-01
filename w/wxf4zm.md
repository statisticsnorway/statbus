---
id: wxf4zm
title: "Drilldown read 2× faster: same answer, branches grouped by key"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzxo"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-4-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
done_at: "2026-11-29T12:11"
done_release: "v2026.12.0"
---

## Goal
statistical_unit_facet_drilldown answers Norway's top level in about 1 s instead of 2 s, with byte-identical output.

## Purpose
The Drilldown and its region map (ppvxg2) wait 2.0 s at Norway's country level; about 1 s is fast enough (owner 2026-11-28 14:33).

## Principle
One canonical sum: jsonb_stats_merge_agg stays the only summation. Same signature and output; the change is the plan, not the answer. Keep SECURITY DEFINER and its search_path as the function has them. A migration based on \sf, doc/db regenerated.

## Details
Measured by buffalo (tmp/ppvxg2-read-study.md, 2026-11-28): the facet read is about 95 ms; each available branch costs about 0.8 s in a nested <@ loop (24 x 138k), and 7 merges run over all facet rows. Shape D (tmp/ppvxg2-read-drill-direct-def.sql): group each branch to its child key and join by equality, FILTER out empty summaries in the merge, filter the facet on the arguments directly so the GiST index is used; jsonb-identical in 15/15 cases (3 unit types x top, 03, 03.01, M, 46+L.68). Out of scope here: a facets argument (which branches to compute) is a separate step, sketched for the owner first; special region or rollup tables were declined by the owner 14:33.

## Depends on

## Acceptance
- [x] A SQL test compares the new function's jsonb with the old one's for the 15 cases and they are equal (red first: the test runs against the old definition kept as a fixture)
- [x] EXPLAIN ANALYZE on the test slot: Norway top level under 1.2 s for enterprise, from 2.0 s
- [x] The Drilldown in Firefox shows the same figures before and after
- [ ] ~~[Owner] Installed on the test slot at a moment the owner picks (worker stopped, migrate, worker started), by hibiscus~~ (not relevant: overtaken: the migration reached the test slot at 15:39 by buffalo's accidental migrate up, before an owner-timed install; check 5 records the owner's keep decision instead, hibiscus, 2026-11-29)
- [x] [Owner] The test slot runs this migration: applied 15:39 by buffalo's accidental ./sb migrate up, kept by the owner's choice (a) at 15:41, recorded in a note here; had the owner chosen (b), only 20261128153804 would have been migrated down

## Notes

2026-11-28 14:37 owner: this rewrite first (same signature, same output), merged quickly; buffalo builds it and stops at master + green CI. hibiscus installs it on the test slot with the owner at a moment he picks. A second step, a facets argument (which drilldown branches to compute, NULL = all as today), is to be shown to the owner as a sketch (buffalo, in tmp/ppvxg2-read-study.md) before it is built, with its own tests.


Taken as claude-opus-4-5 by mistake; the model is claude-opus-5-5 (commit trailer claude-opus-5-5/low). Pushed 7951a467b: migrations/20261128151642_drilldown_groups_each_branch_by_its_child_key, test 423.
landed 7951a46 on master 2026-11-28: db: the drilldown groups each branch by its child key, about 2x faster with the…
check 1: test/sql/423 (7951a467b) compares against the old definition kept as pg_temp.drilldown_before: 9 selections x 3 unit types x 3 dates, 90/90 identical, 0 differing keys; the same check caught a mutant (4/8 differ). 353, 106 pass; 008 fails only on a stale doc/db-security-report.md from the slot's sql_saga 1.6 vs master's v1.15, not this change
check 2: Read-only copy of the migration body on the test slot (ppvxg2_proto_dd_d, rolled back): Norway top, enterprise 2306/1977 ms before -> 1033/1009 ms; local copy 2.0 s -> 1.05 s (EXPLAIN ANALYZE). Slot itself not migrated per owner (hibiscus installs)
2026-11-28 15:39 buffalo ran ./sb migrate up in ~/ssb/statbus_test by mistake, without stopping the worker: the test slot now has 20261128151642 (this task), 20261128152703 (skvfnn) and 20261128153804 (4mbvvw, not yet on master). Checked 15:40: the 9-argument function is in place, /rest drilldown answers 200, no worker tasks queued in 30 min. Check 4 (owner-timed install) was overtaken by this; the owner decides whether to keep it.
2026-11-29 08:32 owner approved the Drilldown in Firefox (figures as before).
check 5: Owner chose (a) keep at 2026-11-28 15:41; the slot has run 20261128151642 since, and the Drilldown answers from it (the owner's Firefox pass 2026-11-29 08:32)
check 3: Owner's Firefox pass on the Drilldown 2026-11-29 08:32 (ppvxg2 check 12) on the slot running 20261128151642: Oslo enterprises 188,463 / 888,635 employees, the same as statistical_unit_facet_drilldown's figures recorded on ppvxg2 check 9
Case counts (hug review 11:11): 15/15 was buffalo's prototype comparison of Shape D (Details: 3 unit types x 5 selections); the test that shipped, test/sql/423 at 7951a467b, widens it to 90 (9 selections x 3 unit types x 3 dates), 90/90 identical, which is check 1's evidence. Check 4 is struck and check 5 holds the owner's keep-or-migrate-down decision (kept, choice (a), 2026-11-28 15:41).
Reflection (open, 2026-11-29, hibiscus): The rule 'Two tasks that ship together... take the second with the first' left a gap for a task already taken by another agent (rabbit owns wxf4zm, I closed it as the Drilldown's reviewer); and the acceptance wording '15 cases' was written before the test widened to 90, so check text and evidence drifted. Writing checks as the observable outcome ('old and new jsonb equal for every case of test 423') instead of a count would have avoided it.
shipped in v2026.12.0 (7951a46)
## History
- 2026-11-28T15:33 todo -> doing/active (take)
- 2026-11-28T16:37 doing/active -> doing/waiting (wait)
- 2026-11-28T19:00 handed to rabbit: buffalo's session ended (closed 2026-11-28 17:48)
- 2026-11-29T12:11 doing/waiting -> done (done); was doing_since: 2026-11-28T15:33; waiting_asked_by: buffalo; waiting_on: check 3 (Firefox same figures) after hibiscus installs 7951a467b on the slot with the owner; Fast Tests CI for a SHA containing it pending (runs keep being cancelled by newer pushes); waiting_since: 2026-11-28T16:37
