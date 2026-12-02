---
id: b06srr
title: "Import job counts warnings on error rows too, and filters can combine them"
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
Errors and warnings are counted independently, and the data page filters errors and warnings in any combination.

## Purpose
Owner 2026-12-02: a person should see what else is wrong in rows that already fail, which needs both counts and filters that combine them.

## Principle
Counts state what the rows hold. 'ok' is its own count (no error, no warning), never total minus errors minus warnings, once the two overlap. Review mode keeps its meaning.

## Details
Seen on job 38 (Morocco sample on slot test): 99,365 errors and 0 warnings, though every row carries warnings, because analysis counts warnings only on rows it will import. Count today: admin.import_job_process (migration 20261202012538) COUNT(*) FILTER (WHERE action = 'use' AND warnings non-empty). Readers that subtract: app/src/app/import/jobs/page.tsx (progress bar ok = total - err - warn), app/src/app/import/jobs/[jobSlug]/data/page.tsx (okCount). Data page filters today: State, Errors and Warnings (is_null / not_null). Agree the toggles with the owner before building.

## Depends on

## Acceptance
- [ ] [Owner] Agrees how the error and warning filters combine on the data page
- [ ] A SQL test shows a row with an error and a warning counted in both error_count and warning_count, and an ok count of rows with neither
- [ ] A Playwright test filters a job's rows by errors and by warnings independently and sees the counts match

## Notes
