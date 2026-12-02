---
id: wv4pmt
title: "A unit lists the data sources of the information it shows"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzz7"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T19:43"
---

## Goal
Each unit's data sources are the sources of the values it shows: its own, plus those of the information taken up from other units.

## Purpose
Owner 2026-12-02: today a legal unit lists every source of its establishments and an enterprise every source below it, so most units show many sources. Listing only the sources of what a unit shows makes the list mean something and shortens it in most cases.

## Principle
A unit lists the data source of each value it shows. Its own values bring their own sources. A value taken up from another unit brings that value's source: a statistic summed (or taken by max: every value considered counts) from establishments into a legal unit, or from legal units into an enterprise, brings the sources of the statistic values that went in; what an enterprise shows from its primary legal unit (or primary establishment, without a legal unit), its name, activity, sector, address, brings those values' sources. A source of information the unit does not show is not listed. Sources are per value: legal_unit/establishment, activity, location, contact and stat_for_unit each carry data_source_id.

## Details
Today: public.timeline_legal_unit_def_for unions the legal unit's own sources (unit, activities, locations, contact, stat_for_unit) with array_distinct_concat of all its establishments' data_source_ids; public.timeline_enterprise_def unions every legal unit's and establishment's sources. Change: a legal unit takes from an establishment only the data_source_id of the stat_for_unit rows that the lu_es_rollup counts (establishments that exist and count in the period); an enterprise takes from a legal unit the sources of the stat values that roll up, and from the primary legal unit (or primary establishment) the sources of the values it shows. Search filter data_source_ids and the export follow from statistical_unit. Migration with doc/db regenerated; tests in SQL.

## Depends on

## Acceptance
- [x] A SQL test: a legal unit with source A and two establishments, one with statistics from source B and one with only a name and address from source C; the legal unit lists A and B, not C. Red on the code before the change
- [x] In that test the enterprise lists the primary legal unit's sources of name, activity, sector and address, and the sources of every statistic value that rolls up to it, and no other
- [x] A statistic taken by max lists the sources of both values considered
- [x] The fast suite and the search filter by data source pass

## Notes


Delegated 2026-12-02 18:57 to stallion in statbus_b, after t0fefx.
check 1: test/sql/453: LU-DS-1 lists {census,nlr,survey} on master (tmp/test-453-red.out), {nlr,survey} after 8410dbc35
check 2: 453.2: EN-DS {census,mi,nlr,other,survey} before, {mi,nlr,survey} after; 453.4 view (full) = stored (partial refresh)
check 3: 453.3: turnover by max, LU-MAX and EN-MAX list {ntr,survey} (was +census)
check 4: fast 151/151 on sql_saga 1.16 image (slot b db moved to statbus-db:dfd74fa1); 107 expected updated (dead LU day no longer lists brreg: stats not rolled); 4xx data-source tests 404..451 pass; slot db filter data_source_ids && '{2}' returns units
8410dbc35. Helpers public.stat_data_source_ids, unit_value_data_source_ids, data_source_codes. Contact source now counted for ES and LU. Full refresh timing on slot b (99k LU): LU 8.7s->7.8s, EN 21.1s->23.0s. Open case decided, not asked: enterprise with both primary LU and primary informal ES lists only the LU's values (principle's 'or').
landed 8410dbc on master 2026-12-02: db: a unit lists the data sources of the values it shows (wv4pmt)
Review (hibiscus 19:41): 8410dbc35 accepted (test red on master, green after; fast 151/151 on sql_saga 1.16; LU {census,nlr,survey} -> {nlr,survey}, enterprise drops sources of what it does not show; partial and full refresh agree). Primary legal unit over primary establishment for an enterprise is right. Fix pending: test number 453 collides with pprqev's 453; stallion renumbers to 454.
Test renumbered 453->454 (453 taken by dromedary's reset test) in f8953ca65; 454 passes.
check 1: 8410dbc35 + 2d22c83ed: test 454: LU with A=nlr (own), B=survey (establishment statistics), C=census (establishment name/address only) lists {nlr,survey}, was {census,nlr,survey}; red on master (tmp/test-453-red.out in statbus_b), green after
check 2: test 454: enterprise lists its primary legal unit's sources and the sources of rolled-up statistics, {mi,nlr,survey}, was {census,mi,nlr,other,survey}; partial and full refresh agree
check 3: test 454: turnover taken by max lists both values' sources {ntr,survey}
check 4: fast suite 151/151 on slot b (sql_saga 1.16); search filter by data source checked on slot b db; export reads data_source_codes unchanged
## History
- 2026-12-02T18:56 todo -> doing/active (take with pprqev)
- 2026-12-02T19:43 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T19:43 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T19:43 doing/review -> done (done); was doing_since: 2026-12-02T18:56; doing_with: pprqev; review_by: rabbit; review_since: 2026-12-02T19:43
