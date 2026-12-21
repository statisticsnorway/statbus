---
id: 76rbaw
title: "Per-type update imports: legal_unit_update and establishment_update"
state: "dropped"
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzt"
created: 2026-12-21
updated: 2026-12-21
dropped_reason: "Already built: Upload Legal Units / Establishments \u003e Advanced \u003e Update only, with dbmsxy changing only the given columns. Master PG Tests 50870439277 at be8bd1731: 426 (only given columns, LU and ES), 427 (coordinates only, update_only), 436 (an update-only file needs only an identifier), 448 (Advanced: Create and update or Update only) and 452 all ok. The palette items moved to 8p81cc check 9 (owner 2026-12-21)."
dropped_at: "2026-12-21T14:22"
---

## Goal
Imports that update existing legal units or establishments offer every column of that unit type, refusing columns the type lacks.

## Purpose
Owner 2026-12-21 (8p81cc answer 1): beside the generic unit update on shared columns, per-type updates carry every column of their own type.

## Principle
Three update kinds: legal_unit_update and establishment_update with all their type's columns, and the generic unit_update (8p81cc) with only shared columns; identifier matching stays in one place; only given columns change (dbmsxy).

## Details
8p81cc does the generic one by extending generic_unit with locations and contact (owner request 1: A2 for simplicity). Owner 2026-12-21 19:18: the upload page's Advanced section already exists and is expanded, not replaced. It already offers, per job: which units it may touch (Create and update = insert_or_update, Update only = update_only, owner 2026-12-02), what empty cells do, and the date format (app/src/app/import/components/import-job-upload.tsx). With dbmsxy only the given columns change. So 'only update existing legal units' may already be Upload Legal Units > Advanced > Update only: first verify what a Legal Unit file in Update only still requires (name? dates?) and what it can set; then expand Advanced only where a legal-unit-only or establishment-only update still falls short. The combined update stays palette-only (8p81cc).

## Depends on

## Acceptance
- [ ] [Owner] jhf chooses new modes or update definitions of the existing modes, recorded in Details
- [ ] A legal-unit update file sets sector and legal form on existing legal units only; an identifier that finds an establishment is refused with the reason; SQL test
- [ ] An establishment update file sets its establishment-only columns on existing establishments only; an identifier that finds a legal unit is refused; SQL test
- [ ] Upload Legal Units and Upload Establishments each have an Advanced tab offering 'only update existing' units of that type, and the command palette offers both; shown in screenshots the owner approves

## Notes

Owner 2026-12-21 (console): legal_unit_update and establishment_update are the specialised choices on the import menu's Advanced > Update page, beside 'Any unit' (8p81cc). They are added to that page when built.

Agreed with the owner 2026-12-21 19:17 (console): each upload page gets an Advanced tab: on Upload Legal Units it offers 'only update existing legal units' (legal_unit_update), on Upload Establishments the same for establishments. The combined update (8p81cc) stays palette-only; the per-type ones are in the palette as well. Supersedes the note above.


## History
- 2026-12-21T14:22 todo -> dropped (drop)
