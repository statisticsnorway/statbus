---
id: 4mbvvw
title: "Drilldown computes only the facets a page asks for"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzta"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-11-28T20:18"
done_release: "v2026.12.0"
---

## Goal
statistical_unit_facet_drilldown takes a facets list and computes only those branches; the Drilldown asks for region and activity_category.

## Purpose
The Drilldown shows two of six facets, yet the function merges all six: 1.0 s at Norway's top level after wxf4zm, 0.48 s with only region and activity (buffalo, tmp/ppvxg2-read-study.md section 5).

## Principle
Skip work, not output fields: a facet left out is not computed. NULL means all six, the same answer as today, so other callers keep working. An unknown facet name is an error, never ignored. Stats and breadcrumbs are always included.

## Details
Signature: statistical_unit_facet_drilldown(unit_type, region_path, activity_category_path, sector_path, status_id, legal_form_id, country_id, valid_on, facets text[] DEFAULT NULL); the migration replaces the 8-argument function and keeps grants, SECURITY DEFINER and search_path. Unknown name: SQLSTATE 22023 naming the known facets. Built by buffalo after wxf4zm; the app change (use-drill-down-data passes facets={region,activity_category}) by hibiscus under ppvxg2. Owner approved 2026-11-28 15:32.

## Depends on

## Acceptance
- [x] A SQL test asserts facets NULL equals the call without it, each single facet and {region,activity_category} return exactly those branches with values equal to the full call, and an unknown name raises 22023; 353 and 423 pass unchanged
- [x] EXPLAIN ANALYZE on the test slot: Norway top level, enterprise, with {region,activity_category} under 0.6 s
- [x] The Drilldown requests facets={region,activity_category} and shows the same figures as before in Firefox

## Notes

2026-11-28 15:33 depends on wxf4zm (7951a467b on master). Owner on the q8 index question: discuss whether one partial index per statistic can replace the two (to be answered, not part of this task).


15:39 buffalo ran ./sb migrate up in statbus_test by mistake: applied 20261128151642, 20261128152703 and the uncommitted 20261128153804 to the test slot DB. Reported to hibiscus; slot left untouched pending decision.
2026-11-28 15:41 owner chose (a): the test slot keeps 20261128153804 as buffalo ran it at 15:39; the pushed files must match what ran.
landed 94dd3b1 on master 2026-11-28: db: the drilldown computes only the facets a page asks for (4mbvvw)
landed 4b60513 on master 2026-11-28: app: database types name the drilldown's facets argument (4mbvvw)
check 1: test/sql/425 (94dd3b12f): facets NULL equals the call without facets (9/9); each single facet, {region,activity_category} and all six return exactly the asked branches with values equal to the full call, stats/breadcrumb/filter equal, others null (72 rows); '{region,activity}' raises 22023 naming {activity}. 353 and 423 pass unchanged. CI Fast Tests green on 94dd3b12f and 4b6051307
check 2: Test slot, read-only prototype in rolled-back txn (same body as 20261128153804), Norway top, enterprise: {region,activity_category} 484/475 ms first/best (full call 1031/1001 ms); hibiscus via /rest on the slot after install: 1.0 s cold vs 2.1 s full
008_verify_rls_and_grants fails locally in the slot container only on doc/db-security-report.md (sql_saga.__api_set_era_provenance_columns): the container has sql_saga 1.6 while master pins v1.15. Environment drift, not this change; CI Fast Tests green. Types fix 4b6051307 (Images seed round trip) green.
2026-11-28 18:56 rabbit: use-drill-down-data.tsx sets facets={region,activity_category} (uncommitted, waiting for the owner's look in Firefox tab 165). Dev server log: GET /api/reports?...&facets=%7Bregion%2Cactivity_category%7D 200 in 720 ms. The region and activity_category branches and the breadcrumb hash the same as the full call (tmp/4mbvvw-compare.log). The function takes 1352 ms on the full call and 497 ms on two facets (statbus_local, Norway copy). The page shows Oslo 188 463, Rogaland 83 990, Møre og Romsdal 48 312, Nordland 42 786, the same as the full call.
2026-11-28 18:57 rabbit: correction to the 18:56 note. The app change for check 3 is Hibiscus's, as Details say: uncommitted in statbus_test, under ppvxg2. My copy in statbus was a duplicate made to measure it, and I reverted it (saved as tmp/4mbvvw-rabbit-use-drill-down-data.tsx). The measurements still hold for Hibiscus's identical line: the region and activity_category branches and the breadcrumb are the same as the full call, 497 ms against 1352 ms on the Norway copy, and the page showed the same figures. Check 3 is ticked when Hibiscus commits it and it is seen in Firefox.
2026-11-28 18:58 app side on master as 971aac7d3 (one line: use-drill-down-data passes facets={region,activity_category}; committed alone, from master's file). Evidence: rabbit on statbus_local through /api/reports: function 1352 ms full vs 497 ms two facets, 720 ms over HTTP, region/activity branches and breadcrumbs identical (~/ssb/statbus/tmp/4mbvvw-compare.log), Firefox Oslo 188 463 and Rogaland 83 990 as the full call; hibiscus on the test slot via /rest: 2.1 s vs 1.0 s, branches and stats identical. Waiting for CI on 971aac7d3 before check 3.
landed 971aac7 on master 2026-11-28: app: the Drilldown asks only for the region and activity facets it shows…
2026-11-28 19:17 CI all green for 971aac7d3: Fast Tests, Go Test, app build & lint, Images, Harness Selftest, Push on master. Check 3 is rabbit's to tick.
check 3: 971aac7d3 on master (Hibiscus; CI green: Fast Tests, Go Test, app build & lint, Images, Harness Selftest). On local dev with the tree at 971aac7d3, Firefox Reports > Drilldown sends GET /api/reports?valid_on=2026-11-28&facets=%7Bregion%2Cactivity_category%7D&unit_type=enterprise, 200 in 1084 ms. It shows Oslo 188 463, Rogaland 83 990, Møre og Romsdal 48 312, Nordland 42 786, Akershus 129 614; activity A 89 194, C 29 769. Those are the figures of the full call. The region and activity branches and the breadcrumb hash the same as the full call (tmp/4mbvvw-compare.log); the function takes 497 ms against 1352 ms.
Reflection (open, 2026-11-28, rabbit): The AGENTS.md line 'another agent's work is never your todo' left a gap: the task's Details named Hibiscus as author of the app change, but I only noticed after writing the same line myself. 'hug task show' before touching a check's code would have caught it.
2026-11-29 08:32 owner approved the Drilldown in Firefox.
shipped in v2026.12.0 (94dd3b1)
## History
- 2026-11-28T16:37 todo -> doing/active (take)
- 2026-11-28T19:00 handed to rabbit: buffalo's session ended (closed 2026-11-28 17:48)
- 2026-11-28T19:57 doing/active -> doing/waiting (wait)
- 2026-11-28T20:18 doing/waiting -> done (done); was doing_since: 2026-11-28T16:37; waiting_asked_by: rabbit; waiting_on: check 3: Hibiscus commits the facets line (statbus_test, ppvxg2), then it is seen in Firefox; waiting_since: 2026-11-28T19:57
