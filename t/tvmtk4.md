---
id: tvmtk4
title: "A failed import job says plainly what went wrong and that nothing was imported"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-17
updated: 2026-12-17
---

## Goal
A failed import job names a non-existent day as such, and its counts show that nothing was imported.

## Purpose
Owner review of vtz970: 2010-02-31 was told to pick another format though its form is right, and failed jobs show Processed 0/1 and '1 ok' for rows never imported.

## Principle
One ticket for the failed-job wording and counts, to keep the task count down. Forward migration only; vtz970's migration is released to master.

## Details
Found by pawprint in ~/ssb/statbus_d/tmp/vtz970/shots/ 07a, 07b, 09. Wording: a well-formed but non-existent day, e.g. '2010-02-31 is not a real day', and the job message does not tell the person to change format when every bad date has the right form. Counts: jobs list Processed and the data page's ok count on a failed job.

## Depends on

## Acceptance
- [ ] SQL test red then green: 2010-02-31 in a YYYY-MM-DD job gives a row error and job message saying it is not a real day, with no advice to change format
- [ ] e2e or test red then green: a failed job's list row and data page say nothing was imported, no 'N ok' counted as imported
- [ ] Owner approved screenshots in a new numbered folder

## Notes
