---
id: facjtn
title: "Tests 404 and 406 fail at master 94dd3b12f"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzxx"
created: 2026-11-29
updated: 2026-11-29
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_b"
done_at: "2026-11-29T03:01"
done_release: "v2026.12.0"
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
- [x] import_318_lu imports about 304 valid rows and import_318_es about 8292 again in test 404, with a few rows still refused for a later-year birth (the 418 rule); README and the generator say how birth dates were capped

## Notes


404: intended. a72a43b6a (f2gx3m) refuses a birth in a later year than valid_from. test/data/318_albania_legal_units.csv has 288/333 rows born after valid_from (synthetic years, README provenance), so 21 rows import, 13 LUs, and establishments of refused LUs report 'Legal unit not found'. Re-blessed in 37a3432db. 406: passes unchanged on a template rebuilt at 6606d8625 (migrate-and-test). The slot-c failure came from a stale template, not a history-losing bug. Fast suite: 147 tests passed.
check 1: tmp/test-facjtn-after.log: both ok at 37a3432db; fast suite green


landed 37a3432 on master 2026-11-29: test: 404 expected output re-blessed for the later-year birth refusal (facjtn)
Reflection (open, 2026-11-29, wolf): The brief suggested 406 might be a real history-losing bug, but it passed on a freshly rebuilt template. The slot-c failure came from a stale template. The guide could say to rebuild the template (migrate-and-test) before diagnosing a 4xx diff.
2026-11-29 01:25 hibiscus: reopened on rabbit's review. 37a3432db re-blessed 404 down to 21 LU / 5 ES rows, so 404 no longer drives an Albania-sized load (its purpose: the analysis-hang regression). Rabbit: cap each row's birth_date at the unit's earliest valid_from in the Albania data (birth dates are synthetic), keep a few later-year rows so the 418 refusal still shows, update test/data/README.md, re-bless so import_318_lu is near 304 valid and import_318_es near 8292. The source extract is not in the repo, so the cap is a documented step over the committed CSVs (318_albania_generate.py can't be rerun). 406: fine, stale template.
2026-11-29 01:40 hibiscus verified 19efb847e (horse): only birth_date changed, on 284 of 333 legal unit rows (establishments file untouched; checked by a cell diff against 19efb847e^). Script test/data/318_albania_cap_birth_dates.py names the 4 kept later-year units (R131999, Q338911, S422445, T430286), idempotent. 404 expected: import_318_lu 300 of 333 (was 304 before the 418 rule, 21 after 37a3432db), import_318_es 8290 of 8439 (was 8292, 5); the 4 kept rows refused with the 418 message; the 2 fewer establishments belong to them.
landed 19efb84 on master 2026-11-29: test: cap Albania birth dates at the unit's first valid_from year, 404 back to…
Capped via test/data/318_albania_cap_birth_dates.py (284 LU rows, only birth_date changed, 01.01.YYYY of the unit's first valid_from year). Kept later-year on purpose: R131999, Q338911, S422445, T430286 (rows 23-26, refused with the 418 error). 404 now: import_318_lu 300/333 imported (was 21 after 37a3432db, 304 before the rule), 289 LUs; import_318_es 8290/8439 (was 5, 8292 before; the 2 missing are establishments of R131999 and T430286, 'Legal unit not found'). Other diff hunks are only the stats aggregates following these counts and analytics task count 45. 404, 406 ok; fast suite 147 passed. Commit 19efb847e.
check 2: 19efb847e: 404 imports 300 LU / 8290 ES, 4 named rows refused by the 418 rule; README and generator docstring describe the cap
Reflection (open, 2026-11-29, rabbit): nothing: the principle 're-bless only what a commit meant to change' caught the first fix, which accepted a re-bless that gutted test 404's volume; on re-review the CSV diff touches only birth_date (284 rows), the script is idempotent (second run leaves the tree clean), and 404 is back to 300/333 LU and 8290/8439 ES with 4 named later-year refusals; CI green for 19efb847e
shipped in v2026.12.0 (37a3432)
## History
- 2026-11-29T01:53 todo -> doing/active (take)
- 2026-11-29T02:16 handed to rabbit: wolf's session went silent (last seen 2026-11-17 19:41)
- 2026-11-29T02:23 doing/active -> doing/review (review: wolf ticked the last own check)
- 2026-11-29T02:23 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-11-29T02:23 review 1 acknowledged by rabbit
- 2026-11-29T02:24 answered review, by rabbit, for rabbit (doing/review -> doing/active):
  > review by rabbit
  The 406 diagnosis looks right: a stale template, and it passes on one rebuilt at 6606d8625. 404: the cause is right (a72a43b6a refuses a later-year birth, as intended), but the re-bless guts the test. It exists to drive analysis through an Albania-sized load (README: 333 LU rows, 8,439 establishment rows, reproducing a hang). It now imports 21 LU rows and 5 establishments, so it no longer covers what it is for. The principle says re-bless only what a commit meant to change, and f2gx3m did not mean to shrink this test. Please keep the volume instead: in 318_albania_generate.py (the birth dates are already synthetic, README) cap each row's birth_date at its unit's earliest valid_from. Regenerate the CSVs, update the README's birth-date line, and re-bless so import_318_lu is back near 304 valid and import_318_es near 8292. Keep a few rows born in a later year so the refusal still shows in this test. Revert 37a3432db's expected file in the same commit.
- 2026-11-29T02:24 doing/active -> done (done); was doing_since: 2026-11-29T01:53
- 2026-11-29T02:24 done -> todo/ready (reopen); was done_at: 2026-11-29T02:24
- 2026-11-29T03:01 todo/ready -> doing/active (take)
- 2026-11-29T03:01 doing/active -> done (done); was doing_since: 2026-11-29T03:01
