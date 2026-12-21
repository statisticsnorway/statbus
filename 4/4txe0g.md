---
id: 4txe0g
title: "Import rows warn on data source nlr although it exists"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-21
updated: 2026-12-21
---

## Goal
An import row whose job names an existing data source carries no data-source warning.

## Purpose
fox's 8p81cc review on slot b (2026-12-21): every row of Legal Unit, Establishment and Unit Update jobs with data source nlr carried a data-source warning, so warnings stop meaning something.

## Principle
Diagnose first (slot data, definition snapshot, or the data_source step); fix the cause, not the message.

## Details
Seen on slot b at master be8bd1731, jobs 22-24 (8p81cc shots-1, 05). The data source code nlr exists on slot b. Unknown whether other slots or the demo data show it.

## Depends on

## Acceptance
- [ ] The cause is recorded with a reproduction (SQL test or slot steps)
- [ ] A SQL test with a job naming an existing data source shows no data-source warning on its rows, red before the fix

## Notes
