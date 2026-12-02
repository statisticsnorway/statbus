---
id: 1p8smc
title: "One small index per statistic for Search's value sort"
state: "dropped"
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzu8"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
dropped_reason: "owner 2026-11-29 11:38: the disk saving costs Search's speed or a paging rework; keep today's indexes, revisit only if disk or write cost becomes a measured problem (numbers in Notes, tmp/1p8smc/)"
dropped_at: "2026-11-29T12:38"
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


2026-11-28 23:29 result of worker duck (statbus_a, Norway copy, 5,230,988 rows; 261,906 with employees). NOT landed: the partial indexes alone make Search much slower. Evidence copied to statbus_test tmp/1p8smc/ (from statbus_a/tmp/1p8smc-*).
Index size: employees today 162+162 MB, partial (WHERE sum IS NOT NULL) 12+12 MB; turnover (no values, enabled for the runs) 157+157 MB -> ~0.
Search first page and from-the-end, Norway/46/46.01, asc and desc.nullslast: today 0.2-3 ms (index scan in order); partial only 1.4-3.0 s / 300-350 ms / 180-210 ms, because Search's order includes the blanks, which a WHERE sum IS NOT NULL index cannot return, so the planner sorts every matching unit (tmp/1p8smc/1p8smc-proto-search-partial-only.log; hibiscus read it).
Top Units (sum IS NOT NULL, LIMIT 15), employees, 432 filter combinations: median/p95/max today 2.6/35/240 ms, partial 5.7/27/46 ms; 192 faster, 130 slower (tmp/1p8smc/1p8smc-bench-*.csv).
Needed for any migration: the desc partial index must be NULLS LAST or a Sort returns; dropping the full indexes loses the planner's estimate for the sum (2.18 M estimated vs 72 k actual, plans 97 ms-12 s), so each statistic needs CREATE STATISTICS on its sum expression.
What would give the gain: Search reads values and blanks as two parts (values from the small index, then blanks by unit_type, unit_id), with paging, from-the-end reversal and the count across the boundary: an app change to Search's paging, for the owner to decide. Checks 1, 2, 4 left open: the comparison exists but the change it compares is not the one to ship.
2026-11-28 23:31 hibiscus, read-only on the test slot (tmp/1p8smc/two-part-blanks.sql/.log): the second part of a two-part Search read, units WITHOUT employees in (unit_type, unit_id) order, uses the existing statistical_unit_unit_idx with no Sort: first page 11 ms (Norway), 49 ms (46), 42 ms (46.01); from the end 4 ms (Norway), 28 ms (46.01). Duck's proto3 (tmp/1p8smc/1p8smc-proto3.log) shows the first part, units WITH a value, on the partial index plus CREATE STATISTICS: 0.08-7 ms. So a two-part read keeps every page fast with ~300 MB less index per statistic. What it costs: Search must know how many units have a value under the filters to page across the boundary; that count took 969 ms for 46.01 here (as slow as today's list count, which Search already runs after the page shows). For the owner: build the two-part read, keep today's indexes, or drop it.
Owner decision 2026-11-29 11:38: dropped. Reasoning: smaller per-statistic partial indexes (12 MB vs 162 MB each) make Search's sort by a statistic 0.2-3 s instead of 0.2-3 ms, since the blanks need a full sort; a two-part read (values from the partial index 0.08-7 ms, blanks via statistical_unit_unit_idx 4-49 ms) would keep it fast but changes Search's paging and needs a count of units with a value under the filters (969 ms for Bergen 46.01). The gain is disk only (about 150 MB per statistic), nobody is short of disk, and the write cost of the full indexes was not measured. Evidence kept in tmp/1p8smc/; revisit if disk or write cost becomes a measured problem.
## History
- 2026-11-28T23:56 todo -> doing/active (take)
- 2026-11-29T00:29 doing/active -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-11-28T23:56
- 2026-11-29T12:38 todo/ready -> dropped (drop)
