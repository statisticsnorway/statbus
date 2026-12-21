---
id: 2twyrx
title: "k8s settings reseal survives a crash between Secret write and push"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzzc"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
doing_since: "2026-12-21T13:54"
stage: "review"
model: "claude-opus-4"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
held_by: ["dove","hibiscus"]
review_by: "hibiscus"
review_since: "2026-12-21T13:57"
---

## Goal
After a crash between writing a Secret and pushing, the next run reseals it so the site repository matches the cluster.

## Purpose
owl's review 2026-12-21, tmp/k8s-review-findings.md finding 3: reseal runs only when resourceVersion moved in this call; a retry PUTs the same content, nothing reseals, and a later sb install --k8s restores old settings.

## Principle
Changed means the repository has not recorded this resourceVersion; one record per object, as values-site.yaml already keeps <svc>Settings.

## Details
cli/internal/k8s/runtime.go:528,562-590,600-622. Read from code, not reproduced.

## Depends on

## Acceptance
- [x] Unit test: writeSettings twice with the commit failing in between reseals on the second run (red before, green after)

## Notes


check 1: TestGitRuntimeRecreateResealsAfterACommitThatNeverLanded: push refused by pre-receive hook, retry; red sealed project-files stale (tmp/2twyrx-red.log), green (tmp/2twyrx-green.log); internal/k8s ok; commit c30c862cf
## History
- 2026-12-21T13:54 todo -> doing/active (take)
- 2026-12-21T13:57 doing/active -> doing/review (review: dove ticked the last own check)
- 2026-12-21T13:57 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-21T18:25 handed to hibiscus: dove's session ended (closed 2026-12-21 14:00)
