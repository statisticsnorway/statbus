---
id: h1dzn7
title: "k8s cluster-setup: diagnose 'make the administrator's token: exit status 1'"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzyv"
created: 2026-12-20
updated: 2026-12-20
parent: "3rpv14"
doing_since: "2026-12-20T18:03"
stage: "review"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["herb","snail","hibiscus"]
review_by: "hibiscus"
review_since: "2026-12-20T20:02"
---

## Goal
sb k8s cluster-setup makes the StatBus administrator's token every time on a freshly re-sited namespace, or fails naming why

## Purpose
Every cluster-setup failure is diagnosed to its cause, so a site's first install never stops on an unexplained error

## Principle
Reproduce first with kubectl's stderr shown (36dbe1337); fix the cause, not a blind retry; minimal change

## Details
Seen once: argo site-up at 7996f129 (20:50 2026-12-20) stopped at 'make the StatBus administrator's token: exit status 1' (tmp/7xqqtt-argo-siteup-token.log). Cause, reproduced on the manual box: a tunnel refresh while the Argo UI port-forward was dead killed the whole tunnel, refusing in-flight kubectl calls (red 17/38, tmp/h1dzn7-tunnel-red.log). Fix 8593e19ff splits the tunnel so a refresh keeps the API ssh: test/k8s/tunnel-refresh-test.sh red 16/34, green 0/25; 15/15 re-sites under 22 refreshes (tmp/h1dzn7-loop3.log). Box deleted. Carried by tonight's full gates at cce5bd545.

## Depends on

- j2bceg
## Acceptance
- [x] The failure is reproduced with kubectl's stderr and its cause recorded
- [x] A test fails before the fix and passes after (tmp/<id>-*-{red,green}.log)
- [x] A loop of fresh re-sites on a box passes with no token failure

## Notes


Cause reproduced on the manual box (argo stack): a tunnel refresh (ops/k8s-box.sh manual env) judged the tunnel dead because the Argo UI port-forward had dropped, killed the whole ssh session and freed the API port, so 17 of 38 in-flight kubectl calls got 'connection to the server 127.0.0.1:36443 was refused' (tmp/h1dzn7-tunnel-red.log). Any argo command run by another agent or gate at 20:51 could have cut the 20:50 run's token call this way.
Fix 8593e19ff: API and UI tunnels each have their own ssh, so a refresh keeps the API. Same run 0 of 25 refused (tmp/h1dzn7-tunnel-green.log). test/k8s/tunnel-refresh-test.sh red 16/34 (tmp/h1dzn7-refreshtest-red.log), green 0/25 (tmp/h1dzn7-refreshtest-green.log). check 3: 15/15 fresh re-sites passed while the UI forward was killed and the tunnel refreshed every 40 s, 22 times (tmp/h1dzn7-loop3.log). Manual box deleted.
check 2: 7a27e53b1 and a3e7ba7cd: NotFound or empty is absent, any other kubectl read error stops (red/green tmp/h1dzn7-argoread-*.log, tmp/h1dzn7-optreads-*.log). 93993c919: free_ports kills only this box's own tunnel (red/green tmp/h1dzn7-tunnelports-*.log).
handed over from herb (claude-opus-5) to snail (claude-opus-5-5): worker session ended; snail landed the remaining commit and closes it
snail: 8593e19ff carried through the full gate set at cce5bd545 on argo and flux (13/13 each, gate-mirror on both), all over the split tunnel; no refused kubectl call.
## History
- 2026-12-20T18:03 todo -> doing/active (take)
- 2026-12-20T18:55 doing/depends -> doing/active (dependency j2bceg)
- 2026-12-20T20:02 doing/active -> doing/review (review: herb ticked the last own check)
- 2026-12-20T20:02 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-24T07:59 handed to hibiscus: snail's session went silent (last seen 2026-12-23 07:55)
