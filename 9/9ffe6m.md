---
id: 9ffe6m
title: "k8s: an upgrade's new .env keys reach the serving pods"
state: "doing"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzz6"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
doing_since: "2026-12-18T01:46"
stage: "review"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
review_by: "hibiscus"
review_since: "2026-12-18T01:46"
---

## Goal
The settings an upgrade generates in the statbus-upgrader pod reach the serving pods in that same upgrade, as on a server.

## Purpose
Today the pods read Secrets statbus-env-<svc>, written only by sb k8s seal/apply from a workstation. A target version that adds or changes a .env key starts with the source's settings, so the site diverges from the server and from its own checkout's .env; a mandatory new key would make the target fail to start and roll back.

## Principle
Mirror the server: the upgrade's config generate is the authority and the upgrade applies it before it starts the target's services. No operator step between, no second source of settings. Keep the cluster wiring in sb k8s (seal, apply) and call it from the upgrade rather than copying it.

## Details
On a server the upgrade runs ./sb config generate and compose recreates the services from the new .env. Found during 0wf7wx (noted 2026-12-04 18:15 on 0wf7wx). Charts: envFrom secretRef statbus-env-<svc> in helm/statbus/templates/{app,db,proxy,rest,worker}.yaml. Sealed secrets live in the site repository (sb k8s seal, cli/internal/k8s/site.go Seal/Apply). The upgrader has a grant on its namespace (sb k8s grants). Rollback must restore the source's settings the same way. Related: 0c9xx0 (one installer), 9vpx9v (install applies .env.config).

## Depends on

- 0wf7wx
## Acceptance
- [x] A gate upgrade to a target that adds a .env key used by app shows the key in the app pod's environment after the upgrade, without sb k8s seal run by hand
- [x] A failed-migration rollback from that target leaves the app pod with the source's settings
- [x] A Go test that renders the per-service settings from a checkout's .env passes after the change (and was red before it)

## Notes

snail 2026-12-18 00:58: built on the branch. 84dc4aa2e: a recreating start in the pod (GitRuntime.Apply Recreate) first PUTs each started service's Secret statbus-env-<svc> from the checkout's .env (k8s.ServiceSecrets, the environment Compose gives it), then commits <svc>Settings (the Secret's resourceVersion) with the version; the chart puts it on the pods as annotation statbus/settings, so changed settings replace pods even at the same image. Rollback writes the source's back the same way (it recreates from the restored checkout). Role: update on the five statbus-env Secrets only. The pod's install now starts serving services with Recreate, as a server's install runs compose up -d. Not done here: sealing the new settings into the site repository's objects/ (needs sops and the age recipient in the pod); the sealed copies stay the install's seed, written up in doc/kubernetes-install.md. d5c9553c7: gate fixtures (happy, failing, big) add .env key K8S_GATE_SETTING for app and db; happy-upgrade checks the app pod has it and PUBLIC_STATBUS_COMMIT_SHORT = <to>; failed-migration checks all five Secrets equal before the upgrade and the app names <from>. Check 3: TestGitRuntimeRecreateWritesTheCheckoutsSettings red against HEAD's runtime ('app settings at the target = map[]', tmp/9ffe6m-red.log), green with the change; selftest 18/18 incl. red fakes settings-stale and settings-kept. Box red/green runs next.

Red on the flux box 01:09 (snail): site from nothing at 7b1f2732 (before the change), happy-upgrade to 17415471 (7b1f2732 + K8S_GATE_SETTING): upgrade completed, but 'FAIL: the app runs without the setting 17415471 adds: K8S_GATE_SETTING=, want set-by-the-target'; the app pod's PUBLIC_STATBUS_COMMIT_SHORT was 7b1f2732 while it ran 17415471 images (the app shows the source commit after every k8s upgrade). Log tmp/k8s-gate/flux-happy-upgrade-17415471.log. Green runs: gates.sh on argo and flux at d5c9553c (fixtures happy aad4750d, failing b02cba7e, noimg e8ef3232, unsigned 21835131).

2b96a889a: the await also wants template statbus/settings at the committed value. Without it, the first start in a fresh pod (same version, settings ''->rv) returned on the old ready db-0, and the StatefulSet then replaced db-0 under the migrations (flux 01:42, tmp/k8s-gate/site-flux-20261218T014122/events.txt: 'Delete Pod db-0'). Red tmp/settings-wait-red.log, test TestGitRuntimeRecreateAtTheSameVersionWaitsForTheSettings.

Green on both boxes at 7ba3a9f2 (scripts 0d9b765d), 2026-12-18. All three checks hold, but the task can't be ticked because it is blocked by 0wf7wx. Check 1: happy-upgrade 7ba3a9f2->5475b29a PASS on flux 02:59 and argo 03:03, app pod K8S_GATE_SETTING=set-by-the-target and PUBLIC_STATBUS_COMMIT_SHORT=5475b29a. Check 2: failed-migration 7ba3a9f2->fa5d0ee0 PASS on flux 03:25 and argo 03:32, all five statbus-env Secrets equal to before and the app names 7ba3a9f2. Check 3: TestGitRuntimeRecreateWritesTheCheckoutsSettings (red tmp/9ffe6m-red.log). Red on the box before: flux 01:09 (test/k8s/README.md). Follow-up fix 2b96a889a: the start waits for the statbus/settings annotation (red tmp/settings-wait-red.log). Without it the settings rollout replaced db-0 under the first start's migrations on flux 01:42. Sites from nothing on both boxes then installed 9 times each with 0 restarts.


check 1: happy-upgrade 7ba3a9f2->5475b29a PASS on flux 02:59 and argo 03:03 (2026-12-18, scripts 0d9b765d): app pod K8S_GATE_SETTING=set-by-the-target and PUBLIC_STATBUS_COMMIT_SHORT=5475b29a, with no sb k8s seal by hand. Red before: flux 01:09 at 7b1f2732->17415471.
check 2: failed-migration 7ba3a9f2->fa5d0ee0 PASS on flux 03:25 and argo 03:32: all five statbus-env Secrets equal to before the upgrade, and the app names 7ba3a9f2.
check 3: TestGitRuntimeRecreateWritesTheCheckoutsSettings: red against the previous runtime (tmp/9ffe6m-red.log, 'app settings at the target = map[]'), green with 84dc4aa2e. go test ./... green at 99fdbf979.
## History
- 2026-12-18T01:46 todo -> doing/active (take)
- 2026-12-18T01:46 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-18T01:46 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
