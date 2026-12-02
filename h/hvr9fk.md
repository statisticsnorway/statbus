---
id: hvr9fk
title: "Admin pages for every list a user may customise"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
Each shipped list a person may customise has an admin page listing its rows with Custom and Enabled, like Unit Sizes.

## Purpose
Owner 2026-12-02: some customisable lists have no admin page (sectors, legal forms, countries, foreign participation, legal relation and reorganisation types, power group types, person roles, tags), so they are only reachable through Getting started uploads or the API.

## Principle
One admin page pattern (app/src/app/admin/unit-size) per list; a shipped row offers only its Enabled switch, as the shipped-rows guard allows; editing makes a custom copy as task a8gdt9 decides.

## Details
Lists with an admin page today: unit_size, data_source, status (Custom column shown), activity category standards (settings). Lists with only a Getting started upload: sector, legal_form, activity_category (custom codes), country (choose country), region_version (region upload). Lists edited nowhere in the app: foreign_participation, legal_rel_type, legal_reorg_type, power_group_type, person_role, tag. Shipped-rows guard: ca83b676d (f2sp06). Edit flow: a8gdt9; read-only shipped rows: t0ys20.

## Depends on

## Acceptance
- [ ] [Owner] Agrees which lists get an admin page
- [ ] A Playwright test opens each new admin page and sees its rows with Custom and Enabled

## Notes
