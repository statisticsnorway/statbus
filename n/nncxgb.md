---
id: nncxgb
title: "Default date format in system settings, editable per import definition"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzw"
created: 2026-12-17
updated: 2026-12-17
---

## Goal
An installation sets its default date format once in system settings; an import definition can override it, and a job can still choose.

## Purpose
Owner 2026-12-17 (after vtz970): some definitions know their file's date format; otherwise the installation's own default should apply rather than a fixed YYYY-MM-DD. Deferred until the import definition editor exists.

## Principle
One chain, each level explicit: job choice, else definition default, else system setting, else YYYY-MM-DD. Wait for the import definition editor before building the definition part.

## Details
vtz970 (4f36c3ed8) added import_definition.date_format (default YYYY-MM-DD) and import_job.date_format, copied at job creation (admin.import_job_derive), chosen on the upload page. This adds the system-settings level and the editor field.

## Depends on

## Acceptance
- [ ] The owner decides when to start, after the import definition editor exists
- [ ] A system-settings date format reaches a new job when the definition does not set one; SQL test red then green

## Notes
