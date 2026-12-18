---
id: 9ffe6m
title: "k8s: an upgrade's new .env keys reach the serving pods"
state: "done"
type: feature
priority: ""
assignee: ["snail"]
labels: []
rank: "zzzzzzzzzzz6"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
model: "claude-opus-5-5"
branch: "feat/k8s-prototype"
worktree: "/Users/jhf/ssb/statbus_c"
done_at: "2026-12-18T01:48"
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
- [x] TestGitRuntimeRecreateWritesTheCheckoutsSettings: a recreating start writes each started service's Secret from the checkout's .env

## Notes

Built in 84dc4aa2e, with the follow-up 2b96a889a. A recreating start in the pod (GitRuntime.Apply with Recreate) PUTs each started service's Secret statbus-env-<svc> from the checkout's .env (k8s.ServiceSecrets). It then commits <svc>Settings (the Secret's resourceVersion) with the version. The chart puts that value on the pods as annotation statbus/settings, so changed settings replace the pods even at the same image. The start's await waits until the workload carries that annotation (2b96a889a, TestGitRuntimeRecreateAtTheSameVersionWaitsForTheSettings). Rollback writes the source's settings back the same way. The Role may update the five statbus-env Secrets only. Not done: sealing the new settings into the site repository's objects/. The sealed copies stay the install's seed (doc/kubernetes-install.md).

Red before the change: TestGitRuntimeRecreateWritesTheCheckoutsSettings failed with 'app settings at the target = map[]' (tmp/9ffe6m-red.log). On the flux box at 01:09, happy-upgrade 7b1f2732->17415471 completed, but the app ran without K8S_GATE_SETTING (test/k8s/README.md).

check 1: happy-upgrade 7ba3a9f2->5475b29a PASS on flux 02:59 and argo 03:03 (2026-12-18, scripts 0d9b765d). The app pod had K8S_GATE_SETTING=set-by-the-target and PUBLIC_STATBUS_COMMIT_SHORT=5475b29a, with no sb k8s seal run by hand.
check 2: failed-migration 7ba3a9f2->fa5d0ee0 PASS on flux 03:25 and argo 03:32. All five statbus-env Secrets were equal to before the upgrade, and the app named 7ba3a9f2.
check 3: TestGitRuntimeRecreateWritesTheCheckoutsSettings green, and go test ./... green at 99fdbf979.
Reflection (open, 2026-12-18, snail): One gap: 'Demonstrate that regression tests detect the defect' covered the settings write but not what it set off. The first box green run hid a second defect: the settings rollout replaced db-0 under the first start. Only a site built from nothing on flux showed it (fixed in 2b96a889a).
## History
- 2026-12-18T01:46 todo -> doing/active (take)
- 2026-12-18T01:46 doing/active -> doing/review (review: snail ticked the last own check)
- 2026-12-18T01:46 review 1 not delivered to hibiscus: no jcode session named hibiscus works in /Users/jhf/ssb/statbus_c; hibiscus's session session_hibiscus_1793348926173_ffff8733f4ad20e1 in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T01:47 answered review, by hibiscus, for snail (doing/review -> doing/active):
  > review by hibiscus
  looks right: red on the flux box before, green gates on argo and flux, Go test red then green (hibiscus)
- 2026-12-18T01:47 answer 1 not delivered to snail: snail's jcode session session_snail_1793046945395_62cadaf04c13733c is closed; snail's session session_snail_1796121180416_df38626c810eae9b in /Users/jhf/ssb/statbus works in another repository, which never gets the board's items
- 2026-12-18T01:48 doing/active -> done (done); was doing_since: 2026-12-18T01:46
- 2026-12-18T01:48 snail read the answer: hug task done 9ffe6m
