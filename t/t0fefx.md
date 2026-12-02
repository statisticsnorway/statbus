---
id: t0fefx
title: "Search download gives data source, postal region and tags"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzh"
created: 2026-12-02
updated: 2026-12-02
doing_since: "2026-12-02T18:42"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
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
- [ ] A CSV and an Excel download of All columns carry data_source_code, postal_region_code and tag_path for a unit that has them, one cell 'a,b' for two data sources
- [ ] The Customize columns dialog lists them in their groups (data source with status and size or its own group, postal region with postal address, tags in their own group)
- [ ] A downloaded file of single-source units imports again through legal_unit_source_dates with no error on these columns

## Notes


Delegated 2026-12-02 18:43 to a worker in statbus_b (slot b, free after lizard). Owner 18:42: persons are not a unit column (they belong to the owner's person-handling work, linking persons to units with roles like owner); the establishment's legal unit identifier is not shown as a search column and may come out another way, no task yet.
## History
- 2026-12-02T18:42 todo -> doing/active (take)
