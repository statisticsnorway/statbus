---
id: dyq6td
title: "Identifier errors lead with the problem and show units by identifiers"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzm"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
Identifier conflict and change errors state the problem first, then show each unit by its identifiers as JSON, wrapped.

## Purpose
Owner review 2026-12-03 of 88xdxv: the conflict message names units by internal id, which nobody can search; the change message buries the problem after two JSON objects.

## Principle
Never expose internal ids; a unit is shown by its identifiers as JSON. Lead with the problem. Wrap in the cell. The owner judges on screen, so deliver a page to look at.

## Details
Change message today: Input {...} matches existing unit {...} but attempts to change cnss_ident from 1000000 to 1e+06 (import_analyse_external_idents ~892). Conflict message today: Identifiers point at different legal units: tax_ident X is legal unit NAME (id N); ... (same function ~924/943, import_analyse_link_establishment_to_legal_unit ~211). Owner's case: hcp_ident 100000027, ice_ident 002083123000062, tax_ident 25274263, cnss_ident 1e+06.

## Depends on

## Acceptance
- [ ] Owner sees both messages on a job data page and approves them

## Notes

duckling's worktree ~/ssb/statbus_d was removed on the owner's request 2026-12-04; its tmp evidence (screenshots, logs) is now under ~/ssb/statbus_test/tmp/duckling-evidence/. Work stays on local branches.
