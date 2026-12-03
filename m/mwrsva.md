---
id: mwrsva
title: "Recreate upgrade serves a stale API schema and takes 19 minutes"
state: "done"
type: feature
priority: ""
assignee: ["rabbit"]
labels: []
group: ""
rank: "zzzzzzzzzzz3"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-03T10:20"
---

## Goal
A --recreate upgrade ends with the API serving the new schema, in minutes, not 19.

## Purpose
An upgrade with --recreate must leave a working site soon after it starts; a stale API or a 19-minute server build makes the upgrade look failed and blocks the operator.

## Principle
Root cause first and reported to hibiscus before a fix; reproduce on a box with a same-sha recreate.

## Details
Seen in ck1crs 0-no-egress run 15068b7f (2026-12-03): after 'Recreating database from scratch ... ok' rest answered PGRST202 for public.auth_status, and the recreate step took 00:20:12 -> 00:39:19. Evidence tmp/ck1crs-recreate-upgrade-progress.log.

## Depends on

## Acceptance
- [x] A same-sha recreate on a box completes with a healthy API and the recreate step timed; root cause recorded

## Notes

Root cause (dromedary, from tmp/ck1crs-recreate-upgrade-progress.log + dev.sh): the upgrader's --recreate runs ./dev.sh recreate-database = delete-db + create-db. (1) 19 min: create-db starts with './sb build all_except_app', which compiles the db image from source on the server (pg extensions: jsonb_stats, pgrx...), 00:20:18 -> 00:38:34; the seed restore and template then take ~45 s. (2) PGRST202: create-db starts rest before the schema exists; create-db-structure restores the seed, and migrate up then applies 0 migrations, so the only NOTIFY pgrst (migrate.go:1317, appliedCount > 0) never fires; the upgrade's 'Starting services' leaves the running rest alone, so it keeps the empty-DB schema cache. Not new: './sb build' in create-db since v2026.03.0 (9473b0648), seed restore in create-db-structure since v2026.09.1 (23b3993ad); not an rc.02 blocker.


dromedary: fix on branch mwrsva-recreate 258ce7f46 (images dispatched, run 47006726216): upgrader --recreate runs ./dev.sh recreate-database-from-images (create-db-from-images never builds; create-db = build + create-db-from-images for developers); seed restore (cli/cmd/seed.go) sends NOTIFY pgrst reload config/schema. Box test: tmp/mwrsva-0-recreate-same-sha.sh, red at master 025426cf, green at 258ce7f46, via tmp/mwrsva-run-both.sh.
Branch mwrsva-recreate fc284952: recreate runs ./dev.sh recreate-database-from-images (no server build); seed restore normalizes sequences then reloadPostgrest. Unit TestRecreateRunsOnThePulledImages red tmp/mwrsva-unit-red.log, green; livedb TestMwrsvaSeedRestoreReloadsPostgrest red tmp/mwrsva-livedb-red.log, green tmp/mwrsva-livedb-green.log. go test ./internal/upgrade and ./cmd pass (TestTypedComposeAuthorityGate needed the literal ./dev.sh executable). Images run 47025513560. Box red/green queued (tmp/mwrsva-run-both.sh) waiting for a Hetzner IP slot.
Rebased onto df0450e66: 9241ada2d, f7f12591b, plus c202aa16b adding on-demand scenarios 0-recreate-same-sha (installed-candidate fork) and 0-recreate-upgrade (FROM baseline), shared lib/recreate.sh; Images dispatched. LXD runs to follow.
tigress 10:15: carry fix on mwrsva-recreate (9f38df563 dbdump/carry.go + service.go recreate arm; b7aa776e2 tip). Hand (statbus_b/tmp/mwrsva-lxd-interactive.log): table set confirmed = public.upgrade, upgrade_state_log, system_info (merged by key); fix rc.04->1f0e20bc recreate: copy-out, recreate+restore 40s, row completed, upgrader active, flag and carry file gone, state log intact, install_last_* kept, auth 200. Scripted LXD (run-forks): RED 12446774 (df0450e6+scenarios) FAIL '✗ row ... is ? after 900s' (row lost, server build); GREEN same-sha b7aa776e PASS 136s (recreate 94s); GREEN cross rc.02->b7aa776e PASS 193s (recreate 126s). Logs statbus_b/tmp/mwrsva-lxd-{red,green-same-sha,green-cross}-scenario.log. Host clean.
Rebased onto master and pushed as f544f96ff (6 commits, 9e14718bb..f544f96ff). go test ./internal/dbdump ./internal/upgrade pass after rebase. LXD evidence (tigress): red 12446774b FAIL row lost after 900s; green same-sha PASS 136s; cross from rc.02 PASS 193s. Ships in v2026.12.2-rc.05.
check 1: f544f96ff on master. LXD scenario 0-recreate-same-sha: red at 12446774b FAIL (row lost after 900s, server build); green at b7aa776e2 PASS 136s, recreate step 94s, auth_status 200, upgrade row completed. Cross rc.02 -> b7aa776e2 PASS 193s. Root cause in notes (server build in create-db; no NOTIFY pgrst after seed restore; upgrade rows lost with the old database).
Reflection (open, 2026-12-03, hibiscus): The task named only the stale API and build time; the lost upgrade row surfaced only in the scripted LXD run. Nothing in the instructions misled.
Harness Selftest failed on e39fba9c2: scenario-selection-test.sh asserted no on-demand scenarios; fixed in 5b8987dcd to assert default = unmarked, on-demand = by exact name (red rc=1 before, PASS after locally).
landed 6f52c40 on master 2026-12-03: install-recovery: on-demand recreate upgrade scenarios, same-sha and…
landed 2509894 on master 2026-12-03: upgrade: --recreate carries the upgrade history and server settings across the…
landed 46f83e2 on master 2026-12-03: install-recovery: recreate scenarios assert the upgrader ends active with its…
landed f544f96 on master 2026-12-03: install-recovery: recreate scenario reads the upgrade log with plain VM_EXEC…
landed 5b8987d on master 2026-12-03: install-recovery: selection selftest accepts on-demand scenarios (mwrsva)
## History
- 2026-12-03T00:43 todo -> doing/active (take)
- 2026-12-03T07:27 handed to rabbit: dromedary's session went silent (last seen 2026-12-01 10:33)
- 2026-12-03T10:20 doing/active -> done (done); was doing_since: 2026-12-03T00:43
