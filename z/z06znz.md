---
id: z06znz
title: "Tests 401, 402, 406, 412 have stale expected output on master"
state: "doing"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-11-30
updated: 2026-11-30
doing_since: "2026-11-30T03:54"
doing_with: "afs5jm"
stage: "active"
model: "claude-opus-5-5"
branch: "review/afs5jm-download-columns"
worktree: "/Users/jhf/ssb/statbus"
---

## Goal
The 4xx import tests 401, 402, 406 and 412 pass on master, with each changed hunk explained by the commit that changed it.

## Purpose
CI's fast tests skip 4xx, so these drifted unseen; a 4xx run can only show a regression once they are green.

## Principle
Diagnose every hunk; bless only what a known change explains; fix any real regression.

## Details
Seen 2026-11-30 00:05 by rabbit at 97b1a56fe plus dbmsxy 1a (tmp/dbmsxy-one-merge/test-4xx.log); the failing hunks don't touch empty cells. 402: the 2015 legal-unit file now has rows refused for a birth date in a later year than valid_from (f2gx3m/418, 2026-11-27), so with review NULL the job waits for review and the rest of the test runs on unprocessed jobs; the expected output is from b534af8e5 (2026-11-27 13:40). Also public.reset now reports sector.added_count. 406: an activity edit by a regular user over part of a period gives 1 row (admin's, unchanged) where 3 were expected; policies show WITH CHECK (true) where edit_by_user_id = auth.uid() was expected (febdra 6244337c7 vs h9mhxe d2e4a9597). That may be a real regression in a regular user's edit. 412: stat_definition rows carry a new trailing column (sum). 401: only the timing class (OK→SLOW) and the analytics task count (114→100).

## Depends on

## Acceptance
- [ ] ./dev.sh test 401 402 406 412 all ok on master, with a note mapping each changed hunk to its cause
- [ ] 406: whether a regular user's partial-period edit of another user's activity is refused or written, decided and asserted

## Notes


## History
- 2026-11-30T03:54 todo -> doing/active (take with afs5jm)
