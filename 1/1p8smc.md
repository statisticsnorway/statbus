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


## History
- 2026-11-28T23:56 todo -> doing/active (take)
