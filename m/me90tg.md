---
id: me90tg
title: "Search filters show each list's current names, with codes"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzt"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T20:32"
---

## Goal
The /search filters for data source, sector, legal form, region, activity category and country show each row's current name with its code.

## Purpose
Owner 2026-12-02, seen at an installation: the Data Source filter lists 'Caisse Nationale de la Sécurité Sociale' seven times and 'AUTRES' four times, while the data source list names them CNSS2016...CNSS2024 and AUTRES2016...AUTRES2020. The filter keeps the names the rows had when the worker last derived, and with only names shown, rows that share a name cannot be told apart.

## Principle
A name is defined in one place, its list table, and every screen reads it from there. The *_used tables say which rows are in use; they do not keep a copy of names that goes stale, or they are refreshed whenever a list row changes. Each filter option shows the name with the code after it, as identifiers now do (f51dxt), so rows that share a name are still distinct.

## Details
Reproduced 2026-12-02 on slot b (rolled back, tmp/ds-used-stale-probe.sql/.out and -slot-b.out): renaming data source nlr leaves data_source_used.name 'National Legal Business Registry' while data_source.name is the new name. Cause: public.data_source_used is a table filled by data_source_used_derive() (MERGE from data_source_used_def), called only from worker.derive_used_tables after statistical units change; public.data_source has no trigger that refreshes it (only shipped_row_guard and prevent_id_update). Same shape: activity_category_used, region_used, sector_used, legal_form_used, country_used. Filter: app/src/app/search/filters/data-source/data-source-filter.tsx labels options by name only; app/src/atoms/search.ts reads data_source_used.

## Depends on

## Acceptance
- [x] A SQL test renames a used data source (and a used sector) and finds the new name in what the search filter reads, without a worker run in between; red on master
- [x] Each of the six filters shows 'name code' per option; two rows with one name show as two distinct options; component test red before, green after
- [x] Checked in Chromium and Firefox on a slot: rename a used data source in its admin page, open /search, the filter shows the new name and its code
- [x] The Country filter lists the installation's domestic country first, as the location forms do, by reusing countryOptions(countries, domesticCountryId) from app/src/components/form/country-options; checked in the browser

## Notes

Owner 2026-12-02 19:46: the Country filter on /search should put the installation's domestic country first, for consistency with the physical location form (app/src/components/form/country-options.ts countryOptions(countries, domesticCountryId), used by general-info-form.tsx). The Country filter already labels 'Name (CODE)'; the other filters should match that label form.


Delegated 2026-12-02 19:47 to stallion in statbus_b.
check 1: test/sql/456: rename custom data source ds456 and sector 9456, data_source_used/sector_used show new names with no worker run; disabled source leaves the list. Red on master (tmp/test-456-red.out: old names, still listed), green d6256d0e8
check 2: app/src/app/search/__tests__/filter-option-labels.test.tsx: 6 filters render 'Name (CODE)', two rows with one name give two options; 6/6 red before (names only), green after
check 3: tests/e2e/search-filters-show-current-names.spec.ts on slot b dev server: renamed custom data source e2eds in /admin/data-sources, /search Data Source filter shows 'E2E renamed … (e2eds)'; passed in chromium and firefox
check 4: Country filter uses countryOptions via countryFilterOptions(rows, settings.country_id): e2e checks first option is 'Morocco (MA)' (domestic) in chromium and firefox; unit test checks order
d6256d0e8 + d7872e82e. Design: <list>_used_row tables keep only the ids the worker derives (PK id); <list>_used views join them to the list table by PK, reading name/code/enabled live. Chosen over a refresh trigger: the used-row tables are small, a PK join costs what reading the copy did, and no trigger on six list tables. region's in-place rename UPDATE in worker.log_region_change removed (view reads the name). Fast suite 148 ok before doc regen, then 002/015/016 regenerated and green; app jest 756/756, tsc and lint clean.
landed d6256d0 on master 2026-12-02: db, app: search filters show each list's current names with codes (me90tg)
landed d7872e8 on master 2026-12-02: test: 016 counts after rebase onto q1xhg4 (me90tg)
Reviewed by hibiscus 20:13: d6256d0e8 + d7872e82e accepted. <list>_used is now a security_invoker view over <list>_used_row ids joined to the list table (enabled filter kept as before in *_used_def); test 456 red/green; Chromium+Firefox check. Waiting: Fast Tests on a SHA containing d6256d0e8 (CI so far carried 3427ec64e's verdict).
check 4: Fast Tests success on cd47eedcc, which contains d6256d0e8 and d7872e82e
## History
- 2026-12-02T19:46 todo -> doing/active (take with pprqev)
- 2026-12-02T20:32 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T20:32 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T20:32 doing/review -> done (done); was doing_since: 2026-12-02T19:46; doing_with: pprqev; review_by: rabbit; review_since: 2026-12-02T20:32
