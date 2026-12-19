---
id: mqfpss
title: "k8s-box: each box keeps its own known_hosts"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-19
updated: 2026-12-19
parent: "3rpv14"
doing_since: "2026-12-19T10:46"
stage: "active"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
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
- [ ] k8s gates pass on both boxes started together

## Notes


check 1: 1323ddc5c: argo rebuild and flux rebuild ran concurrently (15:48), both rc=0; ssh with BatchMode via each box's tmp/<name>/known_hosts works (tmp/k8s-gate/mqfpss-ssh-after-rebuild.log). Red: 14:16 the old script's concurrent up lost the argo key, gates stopped 'Host key verification failed'.
check 2: The ~/.ssh/known_hosts lines for both box IPs are identical before and after the concurrent rebuild (tmp/mqfpss-known-hosts-lines-*.txt); k8s-box.sh no longer runs ssh-keygen -R; down removes the box's own file.
## History
- 2026-12-19T10:46 todo -> doing/active (take)
