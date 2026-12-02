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
Forward migration, deterministic, keeps the edited row's id by turning it custom; a person's content is never lost or overwritten; every reference follows the person's content; afterwards each shipped row equals its factory row except enabled, so the shipped-rows guard holds.

## Details
Scope (owner 2026-12-02 17:09): only what a client could edit through the app. Admin editors that update a row in place, shipped or not (code, name, enabled): unit_size, data_source, status (/admin/unit-size, data-sources, status: update-*.ts .update(validatedFields.data)). Getting started uploads (sector, legal_form, activity_category custom codes, regions, country) only add custom rows and disable shipped ones (admin.prepare_*_custom, *_custom_only_upsert ON CONFLICT (code, custom)), so they never changed shipped content: not in scope. Lists no page edits (foreign_participation, legal_rel_type, legal_reorg_type, power_group_type, person_role, tag): not in scope; admin pages for them are hvr9fk. Import definitions: e334k3. Other admin editors (external_ident_type, stat_definition, activity_category_standard) edit tables without a custom column: not this guard. Factory tables exist for all three in-scope tables (public.unit_size_factory_default, data_source_factory_default, status_factory_default). Repair per in-scope table, for each shipped row (custom false) differing from its factory row: the client's content becomes a custom row (or an existing custom row with that code is used), every reference to the edited row moves to that custom row, the shipped row returns to its factory values and disabled; a factory code with no shipped row returns disabled. public.reset is SECURITY INVOKER and must restore shipped rows as an admin. Morocco 2026-12-02 screenshots: unit_size GE, TPE, PE, ME; data_source MCI, Base2014, DCN, DGI, CNSS2014, CNSS (status not shown).

## Depends on

## Acceptance
- [ ] A SQL test plants an edited shipped unit_size and data_source row, runs the migration, and finds the edited content as a custom row with the same id and the factory row back as shipped and disabled
- [ ] In that test, reset to factory defaults run as an admin user succeeds
- [ ] Released before or with the guard: the RC that carries ca83b676d carries this

## Notes
