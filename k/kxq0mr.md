---
id: kxq0mr
title: "A shipped row with an empty description still refuses a rename"
state: "dropped"
type: feature
priority: "high"
assignee: []
labels: []
group: ""
rank: "00000000000l"
created: 2026-12-02
updated: 2026-12-02
parent: "mna899"
dropped_reason: "Superseded 2026-12-02: the owner chose a BEFORE row trigger over the foreign key to a factory twin; an empty description no longer lets a rename through (the trigger compares whole rows). f2sp06's tests cover a shipped row with an empty description."
dropped_at: "2026-12-02T13:23"
---

## Goal
A shipped row with an empty description is still refused a rename; a test asserts it

## Purpose
Migrations rename codes, fix names and add levels in what StatBus ships, and find those rows by what was shipped. A user's edit to a shipped row makes a migration miss it, fail, or overwrite the user's change. Owner 2026-11-22: we do not prevent customisation (disable a shipped row, add a custom one), we make sure what we provide can be migrated.

## Principle
The database enforces it, whichever path writes (admin page, API, import): what StatBus ships has one source, a read-only factory twin written by migrations, and a shipped row can differ from its twin only in whether it is enabled.

## Details
Owner's design 2026-11-22, played back:
- A foreign key ties a shipped row to its twin, over the columns listed in the key bullet below (enabled stays out). Row-level security cannot do this: it chooses rows and grants choose columns, but neither says these columns on these rows.
- Twin per table, e.g. sector_factory, written only by migrations, readable by all. Its custom column is always false (CHECK).
- The shipped row's foreign key covers the columns a shipped row has as shipped, plus a shipped marker, but not enabled. On sector that is (path, name, description, shipped). Columns derived from those (id, parent_id, label, code) and the time stamps stay out of the key. Editing a name breaks the key; toggling enabled does not.
- Custom rows (custom true) have no twin and stay freely editable. They skip the key with MATCH SIMPLE through a stored column shipped: true for shipped rows, NULL for custom ones. A CHECK ties shipped to custom, and a BEFORE trigger sets it so writers need not name it. It cannot be a generated column, because PostgreSQL refuses ON UPDATE CASCADE over a generated column (prototype 2026-11-29).
- ON UPDATE CASCADE: a migration changes the twin and the shipped rows follow. Reset to factory defaults (50bwaz) becomes a copy from the twin.
Catches for the tests: (1) with MATCH SIMPLE a NULL in any key column skips the check, so a shipped row with a NULL description would be editable; store '' or coalesce in the key columns. (2) A shipped row flipped to custom true would escape; a code in the twin cannot be custom.
Tables with a custom column (doc/db 2026-11-22): activity_category, sector, legal_form, status, unit_size, region_version, country, foreign_participation, legal_rel_type, legal_reorg_type, power_group_type, person_role, tag, data_source, import_definition. Owner: tag, data source and import definition follow the same rule.

Promoted from item 3 of task:mna899.

## Depends on

## Acceptance
- [ ] A shipped row with an empty description is still refused a rename; a test asserts it

## Notes


## History
- 2026-12-02T13:23 todo -> dropped (drop)
