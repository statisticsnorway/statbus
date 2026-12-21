---
id: 76rbaw
title: "Per-type update imports: legal_unit_update and establishment_update"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzt"
created: 2026-12-21
updated: 2026-12-21
---

## Goal
Imports that update existing legal units or establishments offer every column of that unit type, refusing columns the type lacks.

## Purpose
Owner 2026-12-21 (8p81cc answer 1): beside the generic unit update on shared columns, per-type updates carry every column of their own type.

## Principle
Three update kinds: legal_unit_update and establishment_update with all their type's columns, and the generic unit_update (8p81cc) with only shared columns; identifier matching stays in one place; only given columns change (dbmsxy).

## Details
8p81cc does the generic one by extending generic_unit with locations and contact (owner request 1: A2 for simplicity). Whether these are new modes or update definitions of the existing legal_unit and establishment modes is a design question for the owner once 8p81cc lands.

## Depends on

## Acceptance
- [ ] [Owner] jhf chooses new modes or update definitions of the existing modes, recorded in Details
- [ ] A legal-unit update file sets sector and legal form on existing legal units only; an identifier that finds an establishment is refused with the reason; SQL test
- [ ] An establishment update file sets its establishment-only columns on existing establishments only; an identifier that finds a legal unit is refused; SQL test

## Notes

Owner 2026-12-21 (console): legal_unit_update and establishment_update are the specialised choices on the import menu's Advanced > Update page, beside 'Any unit' (8p81cc). They are added to that page when built.
