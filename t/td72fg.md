---
id: td72fg
title: "Upgrade log writes a step and its result on one line"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzz"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
The upgrade log shows 'Applying migration X ... ok (219ms)' once, not the start line and then the whole line again with the result.

## Purpose
Owner review of no.statbus.org (2026-12-03): every migration appears twice in the upgrade log, doubling its length and hiding what happened.

## Principle
A log line states one event once. Where a step prints a start and a result, the log holds the start until its result arrives on the same line (or writes the result alone if other output came between). Terminal output may stay live.

## Details
Seen on no.statbus.org /admin/upgrades log: '12:21:22 Applying migration 20261202134447_... ...' then '12:21:23 Applying migration 20261202134447_... ... ok (219ms)'. Timestamped log writer in cli (upgrade/install log).

## Depends on

## Acceptance
- [ ] An upgrade log on a guest shows each migration once, with its result and duration, and a failing migration still shows its error

## Notes
