---
id: 2psas6
title: "Daemon boot opens the site during a held rollback"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzx"
created: 2026-12-16
updated: 2026-12-16
---

## Goal
A daemon boot keeps the maintenance file while a held rollback's marker exists, until ./sb install settles it.

## Purpose
cleanStaleMaintenance removed the maintenance file whenever no row was in_progress. A held restore failure writes its row 'failed', so any daemon boot (a reboot, a unit restart, ./sb install restarting the upgrader) opened the site on a database whose restore had failed.

## Principle
The site stays closed while any upgrade marker exists or cannot be read, as clearStaleReadOnlyWindow already does. No per-phase special cases.

## Details
Found by the pzrav8 arc rollback-restore-failed-install (run 49847223626): with install now starting the upgrader, the daemon booted on the hold and the arc saw 'maintenance is off during the hold'. Fix in cleanStaleMaintenance (service.go): leave the file when ReadFlagFile returns a marker or an error.

## Depends on

## Acceptance
- [ ] Live-DB Go test TestCleanStaleMaintenanceKeepsTheSiteClosedWhileAnUpgradeMarkerIsHeld fails without the fix and passes with it
- [ ] Arc rollback-restore-failed-install passes with the upgrader restarted after the injected install, maintenance still on during the hold

## Notes
