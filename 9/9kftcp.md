---
id: 9kftcp
title: "Arcs fetch the maintenance page's live log over HTTPS during a hold"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzj"
created: 2026-12-17
updated: 2026-12-17
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-17T09:00"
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
- [x] Both hold arcs pass with the new assertion at the change's SHA, printing the byte count served from tmp/logs/<row log>
- [x] The Caddy handle, progress.go and doc/upgrades.md say the live log is public on purpose and why

## Notes


check 2: Caddy standalone/private templates (handle /upgrade-progress.log), cli/internal/upgrade/progress.go (ProgressLog doc, refreshLegacySymlink) and doc/upgrades.md now say the live log is public on purpose: no login while db and app are down; earlier logs rely on unguessable /logs/ names. Owner decision 2026-12-17.
check 1: Run 50059607592 at 035331d14: rollback-clients-live-install '✓ /upgrade-progress.log during the hold serves the row's log tmp/logs/20261217T133225Z-34-0af1015f-....log (8314 bytes)' and rollback-restore-failed-install '... (8778 bytes)', both PASS. The first attempt (50052385836) failed at the check itself (multi-line VM_EXEC lost its variables); fixed in 035331d14 and checked locally (tmp/9kftcp-local-check.sh). Landed 48275d8eb.
master CI on 48275d8eb: app build & lint, Fast Tests, Go Test, Harness Selftest, Images all success.
landed 433b4b1 on master 2026-12-17: test, doc: hold arcs fetch the maintenance page's live log over HTTPS; the live…
landed 6249595 on master 2026-12-17: doc: earlier upgrade logs are private by their unguessable names (9kftcp)
landed 48275d8 on master 2026-12-17: test: the progress-log assertion runs one single-line command per VM_EXEC…
## History
- 2026-12-17T06:44 todo -> doing/active (take with ck1crs)
- 2026-12-17T08:36 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-17T08:36 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-17T09:00 doing/review -> done (done); was doing_since: 2026-12-17T06:44; doing_with: ck1crs; review_by: rabbit; review_since: 2026-12-17T08:36
