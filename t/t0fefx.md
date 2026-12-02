---
id: t0fefx
title: "Search download gives data source, postal region and tags"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzz5"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T18:56"
---

## Goal
Download all columns on /search gives each unit's data sources, postal region and tags, so the file can be imported again.

## Purpose
Owner 2026-12-02: a downloaded file should go back in through the import; today Download all columns lacks data_source_code, postal_region_code and tag_path, which the import reads.

## Principle
Columns follow the installation's configuration, as identifier and statistic columns do. Several data sources export as one cell 'a,b,c'; loading it back fails on that cell like any unknown code, with no special handling. Persons and an establishment's legal unit identifier are out of scope: persons belong to the owner's person-handling work, the legal unit link waits for the owner's design.

## Details
app/src/app/search/export/export-columns.ts (EXPORT_COLUMN_GROUPS, presets), export-sql.ts (column list, ARRAY_COLUMNS has data_source_codes and tag_paths; postal_region_code is already a column of statistical_unit). Import column names: data_source_code, postal_region_code, tag_path (doc/db import_source_column of legal_unit_source_dates).

## Depends on

## Acceptance
- [x] A CSV and an Excel download of All columns carry data_source_code, postal_region_code and tag_path for a unit that has them, one cell 'a,b' for two data sources
- [x] The Customize columns dialog lists them in their groups (data source with status and size or its own group, postal region with postal address, tags in their own group)
- [x] A downloaded file of single-source units imports again through legal_unit_source_dates with no error on these columns

## Notes


Delegated 2026-12-02 18:43 to a worker in statbus_b (slot b, free after lizard). Owner 18:42: persons are not a unit column (they belong to the owner's person-handling work, linking persons to units with roles like owner); the establishment's legal unit identifier is not shown as a search column and may come out another way, no task yet.
dfd74fa1a (statbus_b). Red: 3 new tests in export-columns.test.ts fail on 2e3d1f706 (tmp/test-t0fefx-red.log); green 139/139 in src/app/search, full jest 741/741. Real export via openExportStream as jorgen (slot db) + createLocalXlsxConverter: header ends ...postal_postplace,postal_region_code,postal_country_iso_2,...,status_code,unit_size_code,data_source_code,tag_path,employees,turnover; enterprise 7860 data_source_code='nlr,survey', LU 1 survey/postal_region_code=1/tag_path=t0fefx.child; xlsx sheet1 holds the same cells. Re-import of the 3 single-source LU rows through legal_unit_source_dates (job t0fefx_reimport3): finished 3/3 imported, errors {} on every row, data_source/tag/postal region resolved. Display-only columns unit_type, *_name are not import columns (dropped by upload column choice). Harness+seed in tmp/t0fefx-*.
check 1: CSV and xlsx of All columns from slot b db: enterprise 7860 data_source_code 'nlr,survey', LU 1 postal_region_code 1, tag_path t0fefx.child (dfd74fa1a)
check 2: EXPORT_COLUMN_GROUPS: postal_region_code in postal_address, new groups data_source (Data source) and tags (Tags); unit test asserts it
check 3: job t0fefx_reimport3 legal_unit_source_dates: finished, 3/3 imported, no row errors; data_source_id, tag_id, postal_region_id resolved
landed dfd74fa on master 2026-12-02: app: search download gives data_source_code, postal_region_code and tag_path…
Review (hibiscus 18:56): accepted. dfd74fa1a: postal_region_code in Postal address, Data source and Tags as own groups, array columns as one comma-separated cell named as the import names them. Red 3 tests on 2e3d1f706, green 741/741.
## History
- 2026-12-02T18:42 todo -> doing/active (take)
- 2026-12-02T18:56 doing/active -> done (done); was doing_since: 2026-12-02T18:42
