---
id: mqfpss
title: "k8s-box: each box keeps its own known_hosts"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzz7"
created: 2026-12-19
updated: 2026-12-19
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-19T11:08"
---

## Goal
ops/k8s-box.sh trusts each box's host key in a file of its own, so concurrent box commands never drop another box's key.

## Purpose
2026-12-19: argo up and flux up ran together; ssh-keygen -R and accept-new on the shared ~/.ssh/known_hosts lost the argo key, and the argo gates failed at once with 'Host key verification failed'.

## Principle
Minimal change: the box's ssh calls use UserKnownHostsFile under tmp/<name>/; the operator's ~/.ssh/known_hosts is not touched.

## Details
ssh-keygen -R at ops/k8s-box.sh lines 138 and 567 rewrite ~/.ssh/known_hosts; test/k8s scripts ssh root@K8S_BOX_IP and read the same file. The env file can carry the option (e.g. GIT_SSH_COMMAND/ssh config) or the scripts take K8S_BOX_SSH_OPTS.

## Depends on

## Acceptance
- [x] argo up and flux up run concurrently, then ssh to both boxes works with BatchMode
- [x] ~/.ssh/known_hosts is unchanged by up, rebuild and down
- [x] k8s gates pass on both boxes started together

## Notes


check 1: 1323ddc5c: argo rebuild and flux rebuild ran concurrently (15:48), both rc=0; ssh with BatchMode via each box's tmp/<name>/known_hosts works (tmp/k8s-gate/mqfpss-ssh-after-rebuild.log). Red: 14:16 the old script's concurrent up lost the argo key, gates stopped 'Host key verification failed'.
check 2: The ~/.ssh/known_hosts lines for both box IPs are identical before and after the concurrent rebuild (tmp/mqfpss-known-hosts-lines-*.txt); k8s-box.sh no longer runs ssh-keygen -R; down removes the box's own file.
check 3: After the concurrent rebuild, gates.sh (1323ddc5c copy) started on argo and flux together: happy-upgrade x2 PASS on each (16:00/16:07 argo, 15:58/16:05 flux), summary-argo.txt/summary-flux.txt.
## History
- 2026-12-19T10:46 todo -> doing/active (take)
- 2026-12-19T11:08 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-19T11:08 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-19T11:08 doing/review -> done (done); was doing_since: 2026-12-19T10:46; review_by: hibiscus; review_since: 2026-12-19T11:08
