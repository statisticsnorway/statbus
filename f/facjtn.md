---
id: facjtn
title: "Tests 404 and 406 fail at master 94dd3b12f"
state: "doing"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-11-29
updated: 2026-11-29
doing_since: "2026-11-29T01:53"
stage: "review"
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_b"
review_by: "rabbit"
review_since: "2026-11-29T02:23"
---

## Goal
404_regression_albania_import and 406_regular_user_edits_part_of_another_users_record pass at master.

## Purpose
4xx tests are not in the fast suite or CI, so their drift goes unseen; each failure is a real difference to explain.

## Principle
Diagnose each hunk; re-bless only what a commit meant to change, fix what it did not.

## Details
Seen 2026-11-29 on slot c with a template at master's schema (tmp/test-5necw2-404-406-without-change.log, while checking 5necw2). 404: import_318_lu valid rows 304 -> 21, rows now refused for birth date in a later year than valid_from (418 rule) and wider error texts. 406: the 2025-only activity edit through location__for_portion_of_valid leaves 1 row (2024-infinity category A) instead of 3 (A, B, A).

## Depends on

## Acceptance
- [x] ./dev.sh test 404_regression_albania_import 406_regular_user_edits_part_of_another_users_record passes, each hunk explained in a note

## Notes


404: intended. a72a43b6a (f2gx3m) refuses a birth in a later year than valid_from. test/data/318_albania_legal_units.csv has 288/333 rows born after valid_from (synthetic years, README provenance), so 21 rows import, 13 LUs, and establishments of refused LUs report 'Legal unit not found'. Re-blessed in 37a3432db. 406: passes unchanged on a template rebuilt at 6606d8625 (migrate-and-test). The slot-c failure came from a stale template, not a history-losing bug. Fast suite: 147 tests passed.
check 1: tmp/test-facjtn-after.log: both ok at 37a3432db; fast suite green


landed 37a3432 on master 2026-11-29: test: 404 expected output re-blessed for the later-year birth refusal (facjtn)
## History
- 2026-11-29T01:53 todo -> doing/active (take)
- 2026-11-29T02:16 handed to rabbit: wolf's session went silent (last seen 2026-11-17 19:41)
- 2026-11-29T02:23 doing/active -> doing/review (review: wolf ticked the last own check)
- 2026-11-29T02:23 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T02:23 review 1 acknowledged by rabbit
