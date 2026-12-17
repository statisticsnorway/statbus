---
id: qjy2eg
title: "Quality check: secondary activity equals primary activity"
state: "done"
type: feature
priority: ""
assignee: ["worker-b"]
labels: []
group: ""
rank: "zzzzzzzzzzrc"
created: 2026-11-26
updated: 2026-11-26
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_b"
done_at: "2026-12-16T18:51"
done_release: "v2026.11.7"
---

## Goal
A quality check lists legal units and establishments whose secondary activity category is the same as their primary.

## Purpose
Owner 2026-11-26 reviewing Data quality: a secondary activity equal to the primary makes no sense; it should not be secondary.

## Principle
One new quality_rule in the catalogue (enum value, a branch in quality_finding_def, wording keyed by the rule); it covers both legal units and establishments, like missing_activity_category. No special-case code outside the catalogue.

## Details
public.activity rows of type primary and secondary for the same unit with the same category_id over overlapping valid_range.

## Depends on

## Acceptance
- [x] Test 411 (or a new test) asserts a unit with secondary = primary is listed and one with different categories is not, for legal unit and establishment
- [x] On the Norway copy the card equals its search list, observed in a browser

## Notes


check 1: test/sql/411 §411.3c on branch quality/default-off-secondary-equals-primary (0fe3b95e1): LU-SECSAME and LU-SECSAME-es1 listed, LU-SECDIFF and -es1 not; RED tmp/test-qjy2eg-1tx1ed-RED.log (invalid enum value), GREEN tmp/test-qjy2eg-1tx1ed-GREEN.log
Norway copy (slot a, 5.23M statistical_unit rows) after migrating and a full worker run: secondary_activity_equals_primary finds 0 units. Confirmed at source: 32,642 LU/ES rows have a secondary activity, none equals the primary; public.activity has no overlapping primary/secondary pair with the same category. Card = search list (statistical_unit_quality) at current_date for every check: 2/2, 161571/161571, 22446/22446, 11010/11010, 17/17, 5/5, 0/0 (tmp/norway-quality-counts.txt). Browser check (check 2) not done.
landed 9383f1f on master 2026-11-26: quality: secondary activity equals primary is a check (qjy2eg)
landed dff701f on master 2026-11-26: quality: checks start switched off except a starting set (1tx1ed, qjy2eg)
shipped in v2026.11.7 (9383f1f)
handed on after v2026.11.7: check 2 open, opus-a's active work
Branch quality/default-off-secondary-equals-primary deleted from origin: git range-diff shows 538c5f8bd = 9383f1f and 0fe3b95e1 = dff701f (identical patches, only rebased).
Check 2 is blocked: the Norway dump is downloaded to slot b (dbdumps/no_20261216_172239.pg_dump, 2.0 GB), but Docker Desktop has been down machine-wide since ~17:40 on 2026-12-16, so it isn't restored. Next: ./sb start all, then ./sb db restore that file --yes, then a worker run, then compare the card and the search list in a browser.
check 2: Norway copy restored on slot b (sb db download no, 2026-12-16; 5,230,988 statistical_unit rows) at 639b8ed7. In Chromium and Firefox, the dashboard card 'Secondary activity equals primary' shows 0, and clicking it opens /search?quality=secondary_activity_equals_primary&unit_type=legal_unit,establishment showing 'total 0 results'. Cross-checks: Units missing region 2 = 2 results, Units missing activity category 161,571 = 161,571 results. Screenshots tmp/qc/no-{chromium,firefox}-dashboard.png, -search-{0,1,2}.png
Owner 2026-12-17: keep the Norway dump statbus_b/dbdumps/no_20261216_172239.pg_dump (2.0 GB, 5.23M statistical_unit rows) for tasks that need a larger dataset.
## History
- 2026-11-26T21:22 todo -> doing/active (take)
- 2026-12-16T18:51 doing/active -> done (done after kikazaru ticked check 2 (release v2026.11.7)); was doing_since: 2026-11-26T21:22
