---
id: ck1crs
title: "Upgrade check on a server without internet says so, and never wedges"
state: "todo"
type: feature
priority: ""
assignee: []
labels: ["release-check"]
rank: "00000000001h"
created: 2026-12-02
updated: 2026-12-02
stage: "design"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
design_question: "**Next release?** ck1crs: an upgrade check on a server without internet says so and never wedges.\n\nThe fix is on master: ed5c90a, plus 15068b7f9 for a scheduled run of the installed version. On rc.04's LXD fleet run 47029526158, scenario 0-no-egress passed:\n- an offline Check names 'cannot reach github.com';\n- a schedule made offline fails at once;\n- ./sb install works while the upgrader runs;\n- nothing starts by itself.\n\nIts final upgrade leg was cut then, because recreate upgrades failed (mwrsva, fixed since). Still open:\n- check 1: you watch it on a manual VM;\n- check 4: the gate scenario is green on an RC;\n- checks 5 and 6: ./sb install heals a scheduled row, and the release card shows no stale install log (child n1zaxg).\n\nThe options:\n- **A. Yes, tag next-release, and strike check 1:** the fleet scenario replays what you would have watched. Checks 4 and 5 come from that release's fleet run, and check 6 needs n1zaxg built (small, app and SQL).\n- **B. Yes, but keep check 1:** it waits for a paid manual VM when you are back.\n- **C. Wait.**\n\nI recommend A. The scenario covers your steps without a paid box."
design_for: "jhf"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
---

## Goal
On a server that loses internet, Check for upgrades and Schedule upgrade report that the internet cannot be reached, and nothing wedges.

## Purpose
Owner 2026-12-02, at an installation: after a clean full install the administrator cut all internet access. The upgrade service then wedged and took two ./sb install runs and a ./sb stop to recover, after which a pending upgrade ran by itself and the next upgrade showed an old log. An operator has two actions, schedule an upgrade or run ./sb install; one of them must heal any state, and losing the network must not need either.

## Principle
Replicate first, then fix, then double-check the fix, then encode it as a release gate. Replicate on a manual VM the owner can connect to and watch, one step at a time, observing each state (the upgrade table rows, the service's journal, the page). No upgrade starts unless a person scheduled it in the current state; a check that cannot reach GitHub records that and changes nothing else. Each upgrade shows its own log. ./sb install heals in one run.

## Details
Timeline as the owner recalls it (to be confirmed by replication): (1) full install on a regular server, recommended setup; (2) all internet access cut; (3) Check for upgrades pressed: the upgrade service (not the worker) failed and the page showed a hard error; Check again and restoring the network did not clear it; (4) ./sb install unwedged it and the page worked again; (5) an upgrade was scheduled, expecting it to clear the state: nothing happened; (6) ./sb install refused: another upgrade was already running; (7) ./sb stop, then ./sb install: unwedged; (8) the services came back and the scheduled upgrade started by itself, from a state tied to the version installed before; (9) the next scheduled upgrade's page showed the log of the earlier failed ./sb install, not its own. Code: cli/internal/upgrade/service.go (check, register, schedule, executeScheduled, the upgrade row states and their log), ./sb install's recovery contract (doc/upgrade-recovery-model.md, doc/upgrade-timeline.md). Related gate: the LXD fleet scenario 0-https-only-egress (6d8av9) covers HTTPS-only egress, not no egress. Manual VM runner: test/install-recovery/README.md.

## Depends on

## Acceptance
- [ ] [Owner] watches the replication on a manual VM: steps 1-9 replayed with no internet after install, each observed state (upgrade rows, service journal, page) recorded in Notes, the owner connected and confirming each step
- [x] The cause of each wrong state is named in Notes with the code that produced it: the hard error on check, the running upgrade that blocked ./sb install, the upgrade that started by itself, the old log on the next upgrade
- [x] After the fix, on a VM with no internet: Check for upgrades shows that the internet cannot be reached and the service stays healthy; restoring the network and checking again lists releases; no upgrade starts unless scheduled; each upgrade shows its own log; recorded on the VM
- [ ] A release gate scenario runs this on the LXD fleet (install, cut all egress, check, schedule, restore, check, upgrade) and is green on the RC that carries the fix
- [ ] ./sb install heals a scheduled row in one run (the row superseded, recorded in upgrade_state_log), and an upgrade scheduled while offline fails at once with the reason on its row
- [ ] After the fix, the release card shows no stale ./sb install log: its 'Last ./sb install' line matches install_last_at and each upgrade row links only its own log

## Questions
- 2026-12-21T17:48 question 1 by hibiscus to jhf:
  **Next release?** ck1crs: an upgrade check on a server without internet says so and never wedges.
  
  The fix is on master: ed5c90a, plus 15068b7f9 for a scheduled run of the installed version. On rc.04's LXD fleet run 47029526158, scenario 0-no-egress passed:
  - an offline Check names 'cannot reach github.com';
  - a schedule made offline fails at once;
  - ./sb install works while the upgrader runs;
  - nothing starts by itself.
  
  Its final upgrade leg was cut then, because recreate upgrades failed (mwrsva, fixed since). Still open:
  - check 1: you watch it on a manual VM;
  - check 4: the gate scenario is green on an RC;
  - checks 5 and 6: ./sb install heals a scheduled row, and the release card shows no stale install log (child n1zaxg).
  
  The options:
  - **A. Yes, tag next-release, and strike check 1:** the fleet scenario replays what you would have watched. Checks 4 and 5 come from that release's fleet run, and check 6 needs n1zaxg built (small, app and SQL).
  - **B. Yes, but keep check 1:** it waits for a paid manual VM when you are back.
  - **C. Wait.**
  
  I recommend A. The scenario covers your steps without a paid box.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf:
  **Next release?** ck1crs: an upgrade check on a server without internet says so and never wedges.
  
  The fix is on master: ed5c90a, plus 15068b7f9 for a scheduled run of the installed version. On rc.04's LXD fleet run 47029526158, scenario 0-no-egress passed:
  - an offline Check names 'cannot reach github.com';
  - a schedule made offline fails at once;
  - ./sb install works while the upgrader runs;
  - nothing starts by itself.
  
  Its final upgrade leg was cut then, because recreate upgrades failed (mwrsva, fixed since). Still open:
  - check 1: you watch it on a manual VM;
  - check 4: the gate scenario is green on an RC;
  - checks 5 and 6: ./sb install heals a scheduled row, and the release card shows no stale install log (child n1zaxg).
  
  The options:
  - **A. Yes, tag next-release, and strike check 1:** the fleet scenario replays what you would have watched. Checks 4 and 5 come from that release's fleet run, and check 6 needs n1zaxg built (small, app and SQL).
  - **B. Yes, but keep check 1:** it waits for a paid manual VM when you are back.
  - **C. Wait.**
  
  I recommend A. The scenario covers your steps without a paid box.

## Notes

Replication runs on the manual box, ops/manual-box.sh (Hetzner cx33, Ubuntu 26.04, stock 'ubuntu' login): up, then setup and install by the guide (ops/manual-box.sh guide), the driver's commands in the logged tmux session that ops/manual-box.sh ssh reattaches, so the owner connects to the same session and watches. manual-box.sh has no way to cut internet yet: add one (for example 'offline' / 'online' via a Hetzner firewall that drops all egress except the operator's SSH, the way an administrator cuts a server off) as part of this task. No manual box is running now (hcloud server list). down when the session ends.


Delegated 2026-12-02 19:25 to a worker from statbus_test: prepare the manual box up to step 1 (full install on the stable channel by the guide) and add offline/online to ops/manual-box.sh, then stop and report ready; the owner watches from cutting the internet on, hibiscus takes over driving then.
landed bc70091 on master 2026-12-02: ops: manual box offline/online cut and restore internet via a Hetzner firewall…
Manual box ready (worker): 62.238.61.46, attach ops/manual-box.sh ssh. Installed stable v2026.12.1 (612bd8ca) via statbus.org/setup.sh + install.sh (guide uses /rc/, deliberately stable). monitor: all ok except backups critical (no backups yet). Upgrader active, channel=stable, interval 6h, listenLoop on upgrade_check/upgrade_apply. public.upgrade: 1 row, id 1 v2026.12.1 completed, 'Installed via ./sb install', log 0-v2026.12.1-20261202T193528Z.log. Stable has nothing newer; prerelease v2026.12.2-rc.01. offline/online in ops/manual-box.sh commit bc7009162 (proof tmp/ck1crs-offline-proof.log). Journal tmp/ck1crs-journal.md. Box online, Check/Schedule not pressed.
Replication (hare, 2026-12-02): cause 1 = git fetch on the main goroutine blocks the watchdog heartbeat: Check -> handleNotification -> discover (service.go:4269) and startup discover (service.go:3944) -> DiscoverTagsViaGit git fetch with 2min timeout (github.go:527) = WatchdogSec=120 -> systemd SIGABRT, restart, same again: crash loop every ~2.5min while offline; no DB row/error says 'no internet'; Check NOTIFYs sent while the unit is restarting are lost. Short outage healed by itself after online (19:51:05). Evidence tmp/ck1crs-journal.md, tmp/ck1crs-step2-crash.log on statbus_test.
Long outage (hare 19:52-20:16, 4 Checks): watchdog crash loop NRestarts 2->10, never start-limit-hit; healed by itself 44 s after online. ./sb install afterwards: nothing to do. Scheduling rc.01 online ran at once with its own log. So the owner's wedge needs scheduling while offline; hare now registers master cd47eedcc online, goes offline, schedules, runs ./sb install, ./sb stop + install, goes online, and watches for a self-started upgrade and the next upgrade's log.
ck1crs replication (hare) DROP cut: Check -> fetch hang 2 min on main goroutine -> watchdog SIGABRT crash loop ~2.5 min, self-heals when online; StartLimit never hit (4 starts/10 min). REJECT cut: fetch fails in 1 ms, service stays healthy (discover returns, service.go:6165-6176) but skips stamping upgrade_last_discover_at (service.go:6404) so the page spins 5 min and shows its safety error page.tsx:607 'Discovery did not complete within 5 minutes': the owner's hard error. Nothing records 'no internet'.
ck1crs schedule offline (hare): upgrade_schedule while offline leaves row scheduled forever: startup discover (service.go:3944) runs before executeScheduled (3953) and is killed each cycle; NOTIFY upgrade_apply lost. ./sb install then refuses: 'a running upgrader owns the upgrade lock and claims scheduled rows itself (within its 30s heartbeat)' (service.go:7988 via install_upgrade.go:45 runInlineUpgradeScheduledWithLock, which does not stop the upgrader; install_refusal.go:57 says wait) = owner step 6.
ck1crs (hare): ./sb stop + ./sb install offline: db down -> step-table install, 'Installation complete', row 13 left scheduled, new log 0-v2026.12.2-rc.01-...210149Z.log. Online: upgrader claimed row 13 by itself (lag 16m48s) and upgraded to cd47eedc = owner step 8 (service.go:3953 claims any scheduled row at startup). Row 13 has its own log, but the release card shows 'Last ./sb install invocation ... log: tmp/install-logs/0-v2026.12.2-rc.01-...' from system_info install_last_* (page.tsx:1075-1090; wrong dir too) = owner step 9. All in tmp/ck1crs-journal.md (statbus_test).
check 2: Hare 2026-12-02 (tmp/ck1crs-journal.md, notes): hard error = page's 5-min timeout because a failed discover never stamps upgrade_last_discover_at (service.go:6165-6176 vs 6404, page.tsx:607), and with a silent DROP the git fetch on the main goroutine trips the watchdog (crash loop); scheduled row stuck = startup discover (3944) runs before executeScheduled (3953); ./sb install refused = running upgrader claims within 30s (service.go:7988 via install_upgrade.go:45), not stopped first; self-started upgrade = ./sb stop + install leaves the row scheduled, claimed 16m48s after network returns; old log = release card reads system_info install_last_* (page.tsx:1075, tmp/install-logs)
Fix plan (hare 21:13), awaiting owner: 1 discover in its own goroutine, single-flight, ~60 s deadline, startup and executeScheduled never wait on it; 2 discover always stamps upgrade_last_discover_at and upgrade_last_discover_error ('cannot reach github.com: ...', cleared on success), page ends Check on either and shows the text; 3 a claimed upgrade that needs the network fails fast with that reason on its row; 4 any ./sb install path that finds a scheduled row supersedes it, recorded in upgrade_state_log; 5 install stops the upgrader first on every path instead of refusing; only a genuinely in_progress upgrade follows the recovery contract; 6 each row shows only its own log, the 'Last ./sb install' line ties to install_last_at, hidden after a later upgrade, right folder. Tests: Go units (blocked git with heartbeat ticking, scheduled claim while discover blocks, install supersedes, install stops upgrader), SQL test for the discover stamps, new LXD scenario 0-no-egress with REJECT and DROP variants.
Owner 2026-12-02 21:32: point 3 = (a) fail fast: an upgrade that cannot reach the network fails at once with the reason on its row; the person schedules again. Owner also accepted ./sb install superseding a scheduled row it finds. Hare builds the fix plan (note 21:13).
hibiscus 21:45: owner wants this fix in rc.02 (cut after it and 4h2hht land green; if it threatens the morning release, revert, cut without, reapply). Split: hare builds the fix + Go/SQL tests and the box double-check; dromedary writes LXD scenario 0-no-egress (hare's assertions; start installed-candidate; offline schedule candidate --recreate fails fast, a second is superseded by ./sb install; online recreate completes with a new log path), red on master, green on hare's SHA; coordinates shared harness files with humpback.
Fix plan (hare 21:13) accepted by the owner at 21:32 with point 3a (fail fast): a claimed upgrade that needs the network fails at once with the reason on its row. Supersedes 'awaiting owner' in the earlier note.
dromedary 76975b93: test/install-recovery/scenarios/0-no-egress.sh (LXD_START=installed-candidate; REJECT then DROP; Check -> upgrade_last_discover_error 'cannot reach github.com', unit active, NRestarts unchanged; schedule --recreate -> failed 'Not started: cannot reach' within 45s; upgrader stopped, schedule, one install.sh rerun exit 0 -> superseded 'Not started: superseded by ./sb install'; restore -> error key gone, releases listed, nothing self-starts; online schedule --recreate -> completed with its own log file on disk; exactly one in_progress in upgrade_state_log). README catalogue row added. Registration is automatic (run.sh selects every scenario file); scenario-selection, lxd-checkpoint-identity, helper-resolution and vm-image tests pass. Red/green runs pending.
landed ed5c90a on master 2026-12-02: upgrade: a server without internet says so on Check, fails a scheduled upgrade…
Fix landed ed5c90ab4 (hare): discover probes github.com (10s) before git fetch, fetch beside live heartbeat, records upgrade_last_discover_error shown on the page; scheduled upgrade without internet fails before claim with reason; ./sb install offline repairs instead of refusing and supersedes still-scheduled rows; serving card shows last install only if newer than the release, real log folder. Red/green: tmp/ck1crs-red-go.log, tmp/ck1crs-red-app.log (statbus_test).
hibiscus review of ed5c90ab4: accepted. Discover probes github.com (10 s) and keeps the watchdog heartbeat during fetch; failure stamps upgrade_last_discover_error and returns. executeScheduled probes release+image hosts before claim and fails the row at once (owner 3a), local channel exempt. ./sb install with a scheduled row offline repairs in place and completeInstallUpgradeRow supersedes still-scheduled rows with 'Not started: superseded by the install of <ver>...'. Remaining evidence: 0-no-egress red/green (dromedary), box double-check (hare), rc.02 ladder.
Check 3 on manual box with ed5c90ab4 (hare, 22:17-22:30): REJECT and DROP cuts: Check records 'cannot reach github.com: this server has no connection to the internet (...)' in system_info upgrade_last_discover_error within 10 s, unit stays active NRestarts 0 (DROP: 3 min, no watchdog kill). Schedule offline -> row failed at once 'Not started: cannot reach github.com ... schedule the upgrade again'. ./sb install offline with a scheduled row: exit 0 in one run, row superseded 'Not started: superseded by the install of ed5c90ab...'. Restore: Check lists releases, error key cleared; scheduled upgrade completed with its own log 17-09c950db-...log; nothing started unscheduled. Evidence tmp/ck1crs-journal.md + tmp/ck1crs-fix-*.log (statbus_test).
check 3: manual box, ed5c90ab4, REJECT+DROP: see note 22:30 and tmp/ck1crs-journal.md
dromedary 0-no-egress red (Hetzner, worktree da75bcd1 = before ed5c90ab4, scenario 0cb79bfff): FAIL at the offline Check: 'upgrade_last_discover_at did not advance within 150s' (log tmp/ck1crs-0-no-egress-red-final.log). Green attempt 1 on ed5c90ab4: discover_error 'cannot reach github.com: ... (no answer within 10s)', NRestarts 0, schedule -> failed 'Not started: cannot reach github.com ...' all pass. It stopped at a harness bug: the scenario used install.sh, which downloads first. Fixed to the installed ./sb install; green rerun in progress. Harness lessons: on Hetzner the cut also takes DNS (public resolvers), so curl returns 6/28 rather than 7.
dromedary green attempt 5 on ed5c90ab (scenario 36d327af9, log tmp/ck1crs-0-no-egress-green-attempt5.log): offline Check, NRestarts 0, fail-fast schedule and ./sb install with the upgrader running all pass. Fails: a scheduled --recreate of the installed sha, then ./sb install offline -> row 'completed' instead of superseded. completeInstallUpgradeRow supersedes only commit_sha <> installed, then records the same-sha scheduled row as completed although it never ran. Reported to hibiscus for hare.
0-no-egress (dromedary): red on da75bcd1 (before the fix) tmp/ck1crs-0-no-egress-red-final.log in statbus_a: offline Check left upgrade_last_discover_at unchanged 150 s. Green on ed5c90ab4 passes Check/fail-fast/install-with-upgrader-running but finds a product gap: ./sb install offline over a scheduled row of the INSTALLED sha (recreate) marks it completed though it never ran (supersede excludes commit_sha = installed). Fix by dromedary (hare's session ended): row completed with recreate cleared, unrun request recorded as not run.
Same-sha fix 15068b7f9 (dromedary), reviewed by hibiscus: a scheduled row of the installed sha that ./sb install did not run ends completed with recreate=false; upgrade_state_log records scheduled -> completed by './sb install (repair)'; install prints that the request was not run. Livedb TestCk1crsInstallOverUnrunSameShaRecreate red/green (tmp/ck1crs-samesha-{red,green}.log in statbus_a). Page reason column: n1zaxg (rc.03).
dromedary green attempts 7-8 on 15068b7f (logs tmp/ck1crs-0-no-egress-green-attempt7.log and -attempt8.log): REJECT and DROP passes fully green: offline Check 'cannot reach github.com:' with NRestarts 0; schedule fails fast with 'Not started: cannot reach'; ./sb install with the upgrader running exits 0 and the upgrader comes back; the unrun same-sha recreate ends completed, recreate=false, logged scheduled -> completed by './sb install (repair)'; online Check stamps a new discovery time and the error key is gone; nothing starts by itself. The final online recreate of the candidate did not finish within 1200s. Recreate step 00:20:12 -> 00:39:19 (19 min), then health checks fail with PGRST202 (auth_status missing from PostgREST's schema cache), and an earlier warning 'column t.queue does not exist' (tmp/ck1crs-recreate-upgrade-progress.log). This is the recreate path, separate from ck1crs.
rc.04 (d10e913d6) LXD fleet 47029526158: 0-no-egress PASS, REJECT and DROP passes (offline Check names 'cannot reach github.com', upgrader NRestarts 0; offline schedule fails fast with the reason; ./sb install with the upgrader running exits 0; unrun same-sha recreate ends completed by ./sb install; online Check clears the error; nothing starts by itself; health 200). Check 4 stays open: its final 'upgrade' leg was cut at 00:41 because the recreate path fails (mwrsva: server-side build, stale PostgREST cache). Restore the leg when mwrsva lands, then tick 4 from that RC's fleet. Log: statbus_test/tmp/rc04-fleet/0-no-egress.log
Where it stands: ships with 1395y7; left is the offline VM run the owner watches at the next RC.
where it stands: landed; closes at the next RC after it is checked on that release (queue item 13).
Back to todo: not in active work; it is checked at the next RC together with whejy4, xf3v06, 07334c (queue item 13).
## History
- 2026-12-02T19:24 todo -> doing/active (take with pprqev)
- 2026-12-17T16:36 doing/active -> todo/ready (give back; was assignee: hibiscus); was doing_since: 2026-12-02T19:24; doing_with: pprqev
- 2026-12-21T17:48 todo/ready -> todo/design (ask)
- 2026-12-22T14:19 answered design, by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Next release?** ck1crs: an upgrade check on a server without internet says so and never wedges.
  >
  > The fix is on master: ed5c90a, plus 15068b7f9 for a scheduled run of the installed version. On rc.04's LXD fleet run 47029526158, scenario 0-no-egress passed:
  > - an offline Check names 'cannot reach github.com';
  > - a schedule made offline fails at once;
  > - ./sb install works while the upgrader runs;
  > - nothing starts by itself.
  >
  > Its final upgrade leg was cut then, because recreate upgrades failed (mwrsva, fixed since). Still open:
  > - check 1: you watch it on a manual VM;
  > - check 4: the gate scenario is green on an RC;
  > - checks 5 and 6: ./sb install heals a scheduled row, and the release card shows no stale install log (child n1zaxg).
  >
  > The options:
  > - **A. Yes, tag next-release, and strike check 1:** the fleet scenario replays what you would have watched. Checks 4 and 5 come from that release's fleet run, and check 6 needs n1zaxg built (small, app and SQL).
  > - **B. Yes, but keep check 1:** it waits for a paid manual VM when you are back.
  > - **C. Wait.**
  >
  > I recommend A. The scenario covers your steps without a paid box.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
