---
id: vhz18x
title: "Shipped rows a user already edited become custom before the guard locks them"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
On upgrade, each shipped row that differs from what StatBus ships becomes a custom row, and the shipped original returns disabled.

## Purpose
Owner 2026-12-02: Morocco renamed shipped rows in place (unit sizes GE/TPE/PE/ME, data sources DCN/DGI/MCI); the guard would lock their own content and reset to factory defaults would be refused.

## Principle
Forward migration, deterministic, keeps row ids so units keep their references; a person's content is never lost or overwritten; the guard then holds: a shipped row equals its factory row except enabled.

## Details
Guard: ca83b676d (f2sp06), not yet in any release (v2026.12.2-rc.01 is b7e03e38d). Factory tables exist for 12 tables (public.*_factory_default); activity_category rows, country, person_role, region_version, tag and import_definition have none, so drift there needs another reference. public.reset is SECURITY INVOKER: run from the admin page it updates and inserts shipped rows, which the guard refuses for a user. Morocco screenshots 2026-12-02 16:37: data_source shipped rows hold codes MCI, Base2014, DCN, DGI, CNSS2014, CNSS; unit_size shipped rows hold GE, TPE, PE, ME.

## Depends on

## Acceptance
- [ ] A SQL test plants an edited shipped unit_size and data_source row, runs the migration, and finds the edited content as a custom row with the same id and the factory row back as shipped and disabled
- [ ] In that test, reset to factory defaults run as an admin user succeeds
- [ ] Released before or with the guard: the RC that carries ca83b676d carries this

## Notes
