---
id: r4w5as
title: "Update information: update legal units, establishments or both from a file"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzq"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
A user updates existing units from a file through one Import entry, choosing legal units, establishments or both.

## Purpose
Owner 2026-12-02 13:18: updating units is its own task, not a mode hidden in a definition list; Erik's coordinates file and partial updates need it.

## Principle
One definition per unit type; which units a job may touch is the job's choice under Advanced on the upload page (owner 2026-12-02 13:44). No unit is created by an update.

## Details
Update information preselects Update only (b8cb60264 made the strategy per job); its Both choice uses the combined generic_unit definition, today's Unit Stats Update. Prototype on local with the owner in Firefox before any migration.

## Depends on

## Acceptance
- [ ] ~~The owner tries the Update information screen on local in Firefox and approves it~~ (not relevant: reworded as an [Owner] check below, rabbit, 2026-12-02)
- [ ] ~~A SQL test: each update definition refuses a row for an unknown unit and changes only the file's columns of an existing one~~ (not relevant: reworded below, rabbit, 2026-12-02)
- [ ] A Playwright test updates a legal unit's coordinates through Update information
- [ ] [Owner] Try Update information on local in Firefox, record approval or rejection in Notes; approval proceeds, rejection revises the prototype
- [ ] A SQL test: an Update only job refuses a row for an unknown unit and changes only the columns present in the file of an existing unit, for legal units, establishments and both

## Notes

Prototype on local for the owner (13:21, uncommitted): legal_unit_update_job_provided and legal_unit_update_source_dates rows on statbus_local (tmp/w3/proto-twin-apply.sql; undo tmp/w3/proto-twin-undo.sql). Legal Units page shows 'Units: Create and update | Update only' (app/src/app/import/components/time-frame-selector.tsx) when the page's mode has an update_only definition; the default stays create-and-update; Update only selects the twin with the same time choice; demo files keep the create definitions. Rolled-back DB prototype with the 1b demo: tmp/w3/proto-twin.log.

13:22: establishment twins added on local too (establishment_for_lu_update_*, establishment_without_lu_update_*; tmp/w3/proto-twin-es-apply.sql; one undo for all six: tmp/w3/proto-twin-undo.sql). Erik's coordinates file on establishment_for_lu_update_job_provided, rolled back (tmp/w3/proto-coords.sql/.log): 811545082 gets latitude/longitude from the job date, postcode kept; unknown 999999999 refused with 'Strategy is update_only but the resolved operation is insert. No matching unit found...' (wording to simplify before landing).
