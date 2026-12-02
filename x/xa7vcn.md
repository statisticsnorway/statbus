---
id: xa7vcn
title: "Import data page shows every warning, also those with no value"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
Each warning stored for an import row shows on the job's data page, as in the Excel download, and the column it is about is marked.

## Purpose
Owner 2026-12-02: job 16 on dev counts 821 warnings, but rows whose only warning is a missing region show an empty Warnings cell, so the page and the download disagree about the same stored table.

## Principle
Display only; the warning rules stay as they are (a location needs a country or a region; a region implies the domestic country; a domestic location without a region is warned). The page reads the same warnings jsonb the download does and leaves nothing out.

## Details
Cause: app/src/components/import/ErrorDisplay.tsx filters out entries whose value is null or empty; import_analyse_location stores a missing region as {"physical_region_code_raw": null} (doc/db/function/import_analyse_location). Fix: show such an entry as '<column>: missing'. Mark the warned column: its header and the warned row's cell in that column get the warning colour (data page app/src/app/import/jobs/[jobSlug]/data/page.tsx).

## Depends on

## Acceptance
- [ ] A Playwright test imports a row whose only warning is a missing region and sees 'Physical region' with 'missing' in its Warnings cell, failing before the fix
- [ ] In that test the Physical Region column header and the warned row's region cell carry the warning colour
- [ ] On dev job 16, rows 142, 143 and 149 show both their birth-date and their region warning, as in the Excel download

## Notes
