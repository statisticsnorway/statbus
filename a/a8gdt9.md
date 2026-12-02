---
id: a8gdt9
title: "Editing a shipped row makes a custom copy and disables the shipped row"
state: todo
type: feature
priority: "high"
assignee: []
labels: []
group: ""
rank: "00000000000i"
created: 2026-12-02
updated: 2026-12-02
parent: "mna899"
---

## Goal
Editing a shipped row in an admin page makes a custom copy with its own code and disables the shipped row.

## Purpose
Migrations rename codes, fix names and add levels in what StatBus ships, and find those rows by what was shipped. A user's edit to a shipped row makes a migration miss it, fail, or overwrite the user's change. Owner 2026-11-22: we do not prevent customisation (disable a shipped row, add a custom one), we make sure what we provide can be migrated.

## Principle
The database enforces it, whichever path writes (admin page, API, import): what StatBus ships has one source, a read-only factory twin written by migrations, and a shipped row can differ from its twin only in whether it is enabled.

## Details
Owner 2026-12-02 09:52 (relayed by hibiscus): fold the Edit-makes-a-custom-copy flow into mna899. Rabbit's points: the copy needs its own code (codes are unique); units keep pointing at the shipped row unless the person asks to move them; reset to factory defaults (50bwaz) turns the shipped row back on.

## Depends on

## Acceptance
- [ ] Editing a shipped row in an admin page makes a custom copy: the person gives the copy its own code, the shipped row is disabled, units keep the shipped row unless the person asks to move them, and reset to factory defaults turns the shipped row back on; a Playwright test walks it on one table

## Notes

Owner 2026-12-02 13:07: pressing Edit on a row StatBus provides shows a small note at the top saying it makes a custom copy; on a row that is already custom, Edit just edits it.

Owner 2026-12-02 13:20: once the trigger foundation is firm, the owner walks through the Edit interaction in the UI: Edit on a shipped row gives a copy to edit, with a small note at the top; Edit on a custom row edits it.
