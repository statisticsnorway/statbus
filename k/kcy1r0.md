---
id: kcy1r0
title: "Fix a failed row's identifiers in the job's data table"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzl"
created: 2026-12-04
updated: 2026-12-04
---

## Goal
A person fixes a clashing row on the failed job's data page, the file's value or the stored identifier, without files.

## Purpose
jhf 2026-12-04: resolving an Identifier mismatch or conflict today means downloading clashes, editing, uploading a correction job and rerunning; editing in place would be faster for a few rows.

## Principle
The same two choices as the What now help: correct the input (edit the row's value and reanalyse it) or correct the stored identifier (an identifier correction with a required note). No silent changes: every stored change is noted on the unit as in 6xfw8b.

## Details
Builds on 6xfw8b (identifier correction job, What now help, clash download). Needs a fully specified interaction: which cells are editable, how a row is reanalysed, how a stored-identifier fix is confirmed and noted, and how swaps across two rows work.

## Depends on

## Acceptance
- [ ] [Owner] jhf approves the interaction design
- [ ] Editing a clashing row's identifier and reanalysing it makes the row ok; a SQL test asserts the row
- [ ] Correcting a stored identifier from the data page changes it and adds the note; a SQL test asserts the identifier and the note

## Notes
