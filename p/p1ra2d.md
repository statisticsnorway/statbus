---
id: p1ra2d
title: "An upload can ignore chosen unknown columns, each picked by the person"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzw3"
created: 2026-11-30
updated: 2026-11-30
---

## Goal
A file with a column its definition does not know uploads when the person picks that column to ignore, one by one.

## Purpose
Owner 2026-11-30 06:33: a file may carry an unrelated column; today (dbmsxy) the person confirms all unknown columns at once. Picking each one makes the choice explicit and is recorded on the job, overriding what the job copied from its definition.

## Principle
Never ignore a column silently: each unknown column is named and chosen; the job's own copy of the mapping records it (Custom, dbmsxy check 13).

## Details
Builds on dbmsxy's 'Upload without them' group confirmation (06:33). Store the choice in the job's copy of the definition's mapping as is_ignored mappings, as the definition itself does (import_mapping.is_ignored), so processing reads one shape.

## Depends on

## Acceptance
- [ ] [Owner] jhf agrees the design (per-column pick in the upload preview, stored as the job's is_ignored mappings), recorded in Notes
- [ ] A Playwright test uploads a file with an unknown column after picking it, and the job records it as ignored

## Notes
