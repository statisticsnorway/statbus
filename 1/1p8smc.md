---
id: 1p8smc
title: "One small index per statistic for Search's value sort"
state: "doing"
type: feature
priority: ""
assignee: ["jcode-1p8smc"]
labels: []
group: ""
rank: "zzzzzzzzzzzl"
created: 2026-11-28
updated: 2026-11-28
doing_since: "2026-11-28T23:56"
stage: "active"
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
---

## Goal
Each statistic's sort uses one index over only the units that report it, replacing today's two full-table indexes, with the same order.

## Purpose
Today each statistic has two btree indexes on statistical_unit (su_ss_<code>_sum_asc_idx and _desc_idx, 160-177 MB each on Norway), yet only 5% of rows report employees and none report turnover on the test slot; the desc scan walks every blank before the values (204 ms worst seen).

## Principle
Same order and results as today, blanks last either way. Measure before choosing, and choose from measurements. Each index's comment states which sort it serves.

## Details
Owner 2026-11-28 22:47 moved it to tonight ('an obvious win'). Techniques to consider: partial indexes, backward scans, a UNION ALL of the value and blank parts, incremental sort, a function or view Search reads through. Indexes are built by admin.generate_statistical_unit_jsonb_indices (migration 20261112154059) for every enabled statistic; Search sorts on stats_summary->code->sum asc or desc.nullslast, then unit_type, unit_id (app/src/app/search, searchOrderApiParam in app/src/atoms/search.ts once ppvxg2 lands). Reports Map's Top Units (ppvxg2) sends the same /rest/statistical_unit order with sum not.is.null, so it uses these indexes too and is measured with them; test/sql/359 section 627.3 (on branch review/ppvxg2-reports-map until ppvxg2 lands) checks it reads an index in order. Measurements so far: tmp/ppvxg2-index-worst.sql/.log, tmp/ppvxg2-index-shape.sql/.log, tmp/ppvxg2-bench.sql/.log/.csv (5,230,988 rows; 261,906 with employees; 0 with turnover). Likely shape: one partial index WHERE stats_summary->code->'sum' IS NOT NULL, read forwards or backwards, plus the blanks after it by an existing (unit_type, unit_id) order; Search's query must then read values and blanks as two parts.

## Depends on

## Acceptance
- [ ] A measured comparison on the Norway copy (index sizes; Search top page by employees and turnover, asc and desc, for Norway, a county and a municipality) before and after, saved in tmp/ and noted here
- [ ] Search's order is unchanged: a test compares the first pages before and after for a statistic with values and one without
- [x] [Owner] The approach is approved before the migration is written
- [ ] Reports Map's Top Units requests (tmp/ppvxg2-bench.sql) are timed before and after on the Norway data, recorded in Notes

## Notes

2026-11-28 21:33 owner: Reports Map's Top Units reads /rest/statistical_unit with Search's filters and order (plus sum not.is.null), so it rides on these indexes; measure its requests too. Today on the test slot: all Norway enterprises by employees desc uses su_ss_employees_sum_desc_idx, 0.66 ms; Gjemnes+C.10+STI uses the region gist index then sorts, 18 ms.

2026-11-28 22:50 owner, approving the approach for tonight: 'If the index work goes the way I expect it should land on master.' (22:47: 'possibly fix those indices. Have someone else prototype and implement that so that we can get those done as well by morning because that's an obvious win'). Land on master when the measurements show the gain and Search's order is unchanged; otherwise stop at a pushed branch with the numbers.

check 3: Owner 2026-11-28 22:50: 'If the index work goes the way I expect it should land on master' — approach approved for overnight implementation, conditional on the measured gain and unchanged order (checks 1 and 2).

2026-11-28 22:56: worker duck spawned in ~/ssb/statbus_a (Norway data; lent by rabbit for tonight). It takes this task itself.


2026-11-28 23:30 jcode-1p8smc (claude-opus-4), slot a, Norway (5,230,988 rows, 261,906 with employees; turnover enabled the documented way in both runs, 0 values). NOT LANDED: the index change alone makes Search slower. Files: statbus_a tmp/1p8smc-* and tmp/journal.md.
SIZES: today's full asc and desc indexes are 162+162 MB (employees) and 157+157 MB (turnover). The partial asc and desc indexes WHERE sum IS NOT NULL are 12+12 MB (employees) and about 0 (turnover).
SEARCH, request unchanged, page of 10, enterprise, valid today; first page and page from the end; asc and desc.nullslast:
before (full indexes), every case reads the index in order: 0.2-1.1 ms employees, 0.2-3.2 ms turnover.
partial only: a Sort over the filtered set every time. Norway 1.4-3.0 s, county 46 300-350 ms, municipality 46.01 180-210 ms. Cause: Search's order includes the blanks, and a partial index cannot return them.
TOP UNITS (tmp/1p8smc-bench-top.sql = ppvxg2-bench with Top Units only; the map drilldown hit the 120 s timeout on this slot). 432 combinations, warm ms:
employees before: median 2.6, p95 35, max 240.
employees, partial + CREATE STATISTICS: median 5.7, p95 27, max 46.
192 combinations got more than 2 ms faster and 130 more than 2 ms slower. Turnover is 0.2 ms in both.
FINDINGS: (1) The DESC partial index must be NULLS LAST, or a Sort comes back. (2) Dropping the full indexes loses the planner's statistics on the sum expression (estimates 2.18M rows, actual 72k; the plans went bitmap+Sort at 97 ms or a gist walk at 12 s). CREATE STATISTICS on each expression is needed. (3) Search's two directions keep unit_type, unit_id ascending in both, so one index cannot serve both by a backward read.
TO GET THE GAIN: Search must read values and blanks as two requests. Values come from the partial index. Blanks are read by (unit_type, unit_id) with a filter sum IS NULL, i.e. statistical_unit_unit_idx. Offsets, the tail-page reversal and the count have to span the boundary between the two (app/src/atoms/search.ts performSearchAtom). That is an app paging change, so it is for the owner to decide. No migration written. The slot is restored: prototype indexes dropped, turnover disabled again.


## History
- 2026-11-28T23:56 todo -> doing/active (take)
