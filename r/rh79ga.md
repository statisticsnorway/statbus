---
id: rh79ga
title: "Shutdown during rollback is recorded as ROLLBACK_FAILED_DB_RESTORE"
state: "done"
type: feature
priority: ""
assignee: ["calf"]
labels: []
group: ""
rank: "zzzzzzzzzzzj"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-4"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-03T20:43"
---

## Goal
A stop signal during the rollback tail leaves a marker the next upgrader resumes from, not a terminal hold.

## Purpose
Kubernetes deletes the upgrader pod routinely (drain, sync, eviction), and servers restart their service; one such stop during a rollback must not leave a site in maintenance with sb install as the only way out.

## Principle
A cancelled context is not evidence about the database. Record a failure only on an observed failure. Do not add a k8s-only branch to the ladder.

## Details
Mechanism: service.go signal.NotifyContext cancels ctx on SIGTERM on both platforms (Docker: systemctl stop/restart in the same window). Walk (tmp/journal-k8s-walk.md, flux, 13:45, c1b7dx): upgrade 26 18a89862->afed350d (failing-migration fixture). The restore finished ok (0.1s), then the pod was deleted. 1-4 s later, restoreAndFinalize -> startRollbackDatabaseOnly -> StartDatabaseRouteServingMustBeStopped returned a ctx-cancel error; holdRollbackRestoreFailure wrote phase rollback-restore-failed with ROLLBACK_FAILED_DB_RESTORE. The successor pod saw the marker and held. Since 59406c183 the k8s await error wraps context.Canceled ('stopped while waiting'), so errors.Is(err, context.Canceled) can tell a stop from a failure. Related: 1395y7.

## Depends on

## Acceptance
- [x] Deleting the upgrader pod at any rollback step after the restore starts ends with the successor finishing the rollback: row rolled_back, probe restored, maintenance off, site 200, zero manual steps (test/k8s/run.sh killed-during-rollback on flux and argo).
- [x] On Docker, a SIGTERM to the service in the same window, then the service restarting, ends with row rolled_back, probe restored, maintenance off, site 200, zero manual steps (install-recovery scenario).

## Notes

snail 13:53: top priority for hibiscus: blocks the k8s killed-during-rollback gate (c1b7dx). Order with the others: rh79ga, 1395y7, b39h6s, z73ets.

Held state captured on flux before reset: tmp/rh79ga-flux/ in /Users/jhf/ssb/statbus_c on feat/k8s-prototype. Files: marker.json (phase rollback-restore-failed), row26.txt (in_progress), upgrade-26.log (the killed pod's full progress log, its stdout is gone with the pod), successor-upgrader-74b47f9f4c-2gdrl.log, pods.txt, maintenance-cm.yaml. Reproduce on a server with systemctl stop in the same window. Top priority per snail; master first, then c1b7dx rebases.


Local on master (not pushed): be9bf4919 fix + unit tests (RED before: the test reproduced 'ROLLBACK_FAILED_DB_RESTORE ... context canceled'; GREEN after; go test ./... ok). 19bcf880c arc postswap-rollback-stop (stall the restore, systemctl stop, release, start: expects rolled_back, maintenance off, /rest 200, data identical). The Docker run needs pushed refs + images; waiting on the reviewer.
landed df426c6 on master 2026-12-03: test(install-recovery): arc postswap-rollback-stop (rh79ga)
Docker RED genuine: arc run 47143059309 at 7582ceeb6. postswap-rollback-stop: after systemctl stop the marker became rollback-restore-failed / ROLLBACK_FAILED_DB_RESTORE '... docker compose ps -a: context canceled'. Fix commit is now 435f20ec4 (local, signed).
Evidence so far (calf). Unit: TestRollbackTailStoppedLeavesMarkerForSuccessor RED on 2630627b7 (tmp/test-rh79ga-red.log: 'ROLLBACK_FAILED_DB_RESTORE ... docker compose ps -a: context canceled'), GREEN with the fix (tmp/test-rh79ga-green.log). TestRollbackStoppedClassification pins the rule. go test ./... 26 ok at 71ee973bb. Docker RED: arc postswap-rollback-stop, run 47143059309 at 7582ceeb6: marker step=rollback phase=new-sb-upgrading while parked, then after systemctl stop phase=rollback-restore-failed / ROLLBACK_FAILED_DB_RESTORE with the same 'context canceled' text (tmp/arc-red-47143059309/stop-job.log). Fix pushed as 435f20ec4 (arc df426c6bd); GREEN run pending at 435f20ec4.
landed 435f20e on master 2026-12-03: fix(upgrade): a stop during the rollback is not a rollback failure (rh79ga)
check 2: Docker GREEN: upgrade-arc-harness run 47156182871 at 435f20ec4, arc postswap-rollback-stop PASS. systemctl --user stop (SIGTERM) while the rollback restore was parked; marker stayed step=rollback with no rollback_failure_code; the unit restart finished it: row rolled_back 24s after restart, maintenance off, /rest/rpc/auth_status 200, clean-slate fingerprint post-rollback == post-A, demo counts match; no manual step. RED before the fix: run 47143059309 at 7582ceeb6 (marker rollback-restore-failed, 'docker compose ps -a: context canceled'). Log: tmp/arc-47156182871/all.log
Check 1 (k8s, flux+argo) stays open: runs after rh79ga is rebased into feat/k8s-prototype (k8s paused).
check 1: Counted run 2026-12-03 20:11-20:37, FROM 863a72af9 (feat/k8s-prototype, rh79ga rebased in), run.sh/gates.sh c228a9c35, failing fixture b0ab01a8: killed-during-rollback PASS on flux (20:28:52) and argo (20:37:10): 'a new upgrader pod finished the interrupted rollback'; gates.sh end-state judge clean: row rolled_back, maintenance data empty, read-only off, all pods 1/1, site serving, no manual step (tmp/k8s-counted-2011-summary.txt, tmp/k8s-gate/{flux,argo}-killed-during-rollback-b0ab01a8.log). run.sh deletes the pod on 'Returning the site to the source version'. The earlier window (pod deleted on 'Restoring database from', mid restore) was walked by hand on flux at 19:33 (863a72af9 -> 875933bc, 368 MB pad): dying pod recorded no failure, successor and source upgrader finished: row 5 rolled_back, probe and pad restored, maintenance off, read-only off, 200, zero manual steps (tmp/journal-k8s-walk.md 19:33, tmp/k8s-walk-kdr-1932/). That walk needed c998a0709+4577fafda (handover is not a death).
Reflection (open, 2026-12-03, calf): The rule 'Docker behaviour stays byte-identical except for intended fixes' plus 'one ladder' guided me well. Gap: nothing told me that a k8s rollback hands over to the source's upgrader mid-rollback, so the death-history budget silently counted that planned replacement as a death; I found it only by walking the kill point by hand after the fix.
## History
- 2026-12-03T14:51 todo -> doing/active (take)
- 2026-12-03T20:43 doing/active -> doing/review (review: calf ticked the last own check)
- 2026-12-03T20:43 review 1 delivered to rabbit (session_rabbit_1796250486666_5ba25b05d7745b45)
- 2026-12-03T20:43 doing/review -> done (done); was doing_since: 2026-12-03T14:51; review_by: rabbit; review_since: 2026-12-03T20:43
