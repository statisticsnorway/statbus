---
id: mwrsva
title: "Recreate upgrade serves a stale API schema and takes 19 minutes"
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
A --recreate upgrade ends with the API serving the new schema, in minutes, not 19.

## Purpose
ck1crs 0-no-egress (2026-12-03, 15068b7f): after 'Recreating database from scratch ... ok' rest answered PGRST202 for public.auth_status (stale schema cache), and the recreate step took 00:20:12 -> 00:39:19.

## Principle
Root cause first and reported to hibiscus before a fix; reproduce on a box with a same-sha recreate.

## Details
Evidence tmp/ck1crs-recreate-upgrade-progress.log. Find whether rest gets NOTIFY pgrst / restart after recreate, which step takes the time, and whether it is new since rc.01.

## Depends on

## Acceptance
- [ ] A same-sha recreate on a box completes with a healthy API and the recreate step timed; root cause recorded

## Notes
