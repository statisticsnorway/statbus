---
id: 9kftcp
title: "Arcs fetch the maintenance page's live log over HTTPS during a hold"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzy"
created: 2026-12-17
updated: 2026-12-17
---

## Goal
Recovery arcs assert that Caddy serves the row's own log at /upgrade-progress.log while the site is held in maintenance.

## Purpose
The maintenance page shows the live upgrade log from the fixed public address; since ac9968 that address is a link to the row's log, and no automated test fetched it through Caddy, only read the file on disk.

## Principle
Assert the served bytes against the row's log file named by public.upgrade.log_relative_file_path. The address is public by design (no login while the database and app are down); record that at the Caddy handle, progress.go and doc/upgrades.md, as the owner decided 2026-12-17.

## Details
Helper assert_progress_log_serves_row_log in test/install-recovery/lib/assertions.sh; called during the holds of rollback-clients-live-install and rollback-restore-failed-install.

## Depends on

## Acceptance
- [ ] Both hold arcs pass with the new assertion at the change's SHA, printing the byte count served from tmp/logs/<row log>
- [ ] The Caddy handle, progress.go and doc/upgrades.md say the live log is public on purpose and why

## Notes
