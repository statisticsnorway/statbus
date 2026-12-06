---
id: 9ffe6m
title: "k8s: an upgrade's new .env keys reach the serving pods"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzv"
created: 2026-12-05
updated: 2026-12-05
parent: "3rpv14"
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
- [ ] A gate upgrade to a target that adds a .env key used by app shows the key in the app pod's environment after the upgrade, without sb k8s seal run by hand
- [ ] A failed-migration rollback from that target leaves the app pod with the source's settings
- [ ] A Go test that renders the per-service settings from a checkout's .env passes after the change (and was red before it)

## Notes
