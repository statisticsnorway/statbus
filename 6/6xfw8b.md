---
id: 6xfw8b
title: "Fix invalid identifiers: download them and clear them with an update job"
state: "doing"
type: feature
priority: ""
assignee: ["fixids"]
labels: []
group: ""
rank: "zzzzzzzzzzzv"
created: 2026-12-03
updated: 2026-12-03
doing_since: "2026-12-03T13:06"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus"
---

## Goal
A job with identifier errors lets a person download its identifier columns and clear wrong stored identifiers, with a note why.

## Purpose
Owner workflow 2026-12-03: units loaded one year with wrong identifiers make next year's import fail, because an identifier changed. Today there is no direct way to clear the wrong stored values so the next import can repopulate them.

## Principle
One clear workflow under its own heading 'Fix invalid identifiers' on the job: (1) download CSV or Excel with the identifier columns of the failing rows, (2) create a job to upload corrected identifiers, prepared as Upload > Advanced > Update only + Empty clears. Also a command palette command for the same. Notes are additive by default: an uploaded note is added to the unit's notes, never replacing them. Suggest writing a note on why values were cleared or kept. Plan first, owner approves, then build.

## Details
Related: job clone (with settings / with upload), Advanced: Create and update vs Update only, Empty keeps vs Empty clears, the job data page error download, identifier conflict messages (88xdxv, dyq6td).

## Depends on

## Acceptance
- [ ] Owner approves a written plan (screens, the download's columns, the prepared job's settings, notes behaviour)
- [ ] From a job with identifier errors, the download gives only identifier columns of the failing rows, and the prepared Update/Empty-clears job clears a wrong identifier so a following import repopulates it (SQL test red then green)
- [ ] An uploaded note is added to existing notes, not replacing them (test)
- [ ] The workflow is shown in Chromium and Firefox with screenshots read
- [ ] [Owner] jhf approves the agreed flow recorded in this task's notes; approval starts the build
- [ ] A failed job's 'Identifier clashes' download (CSV and Excel) holds only clash rows with row_id, unit_type, name, plain identifiers, _existing/_upload/<code> per clashing type, notes; 'Errors without identifier clashes' holds the other error rows (SQL and vitest)
- [ ] A correction job changes identifiers incl. a swap and appends notes; missing new value or note, or mismatched existing value or unit_type, is an error; under Empty clears an empty new value removes the identifier; the demo example file imports as designed (SQL test red then green)
- [ ] Rerunning the failed job via clone settings and upload imports the rows that failed before (SQL test)
- [ ] Data page Download menu, palette Download sub-page and 'Create job to correct identifiers' observed in Chromium and Firefox, screenshots read and attached

## Notes


Jørgen H. Fjeld set assignee ["piglet"] here at 2026-12-03T13:06:48Z (commit b0a6ac5a4ce6 "hug task set 6xfw8b"); the board had ["fixids"]; kept ["fixids"]


Plan sent to hibiscus 2026-12-03 13:07 for owner approval. Findings: Empty clears never deletes external_ident (helper_process_external_idents MERGE skips empty cells); unit_notes has no import column today.
Agreed flow with jhf 2026-12-03 (so far): Command palette first; job page button when clashes detected. Failed job offers two downloads: 'Errors without identifier clashes' (fix+reupload as usual) and 'Identifier clashes' (rows with any clash go here only). Clash = unstable identifier (stored differs from file for same unit) or identifiers pointing at different units; in-file duplicates are not clashes. Clash file: row_id,unit_type,name,<agreeing idents>,<code>_existing,<code>_upload,<code>,notes. New import mode+single definition 'identifier_correction' (update_only, no time frame, regular identifiers only in v1); steps: identifier_correction analysis, edit_info, metadata. Analysis: unit found from all given existing values with normal-upload strictness; unit_type only validated; new value must pass type rule, not be held by a unit outside job (swaps within job allowed); notes required. Processing in one batch: delete old idents, insert new, append note 'code old -> new: note' to unit_notes. No enabled=false history: notes only. Then rerun the failed job via clone settings and upload.
Agreed: correction job not linked to the failed job (person reruns via clone settings and upload). Job data page: one Download button opens a menu with headings (Errors without identifier clashes, Identifier clashes, Warnings, Held back, OK rows, All rows), each with CSV/Excel, shown when count>0. Palette: 'Download job <slug>...' opens a sub-page with the same headings (also findable by typing at top level); 'Create job to correct identifiers' everywhere. Correction row without a new value is an error (download errors and continue).
Agreed: removing an identifier happens only in the correction job, via the same Advanced 'Empty clears' setting (Empty keeps: empty new value = row error; Empty clears: removes it, existing must match, note required, unit must keep >=1 identifier). Normal update jobs never remove identifiers (they may use any unique subset). Correction file must carry at least one <code>_existing/<code> pair (header check refuses otherwise); the download includes pairs only for identifier types that clash in that job; other identifier columns stay plain to find the unit.
## History
- 2026-12-03T13:06 todo -> doing/active (take)
