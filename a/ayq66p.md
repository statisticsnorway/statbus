---
id: ayq66p
title: "Database first start proves completion with a marker"
state: todo
type: feature
priority: "high"
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzr"
created: 2026-12-02
updated: 2026-12-02
---

## Goal
A database whose first initialization never finished can never start as healthy.

## Purpose
A kill during initdb, before init-db.sh writes its sentinel, leaves a cluster that boots healthy with no roles (seen on Kubernetes, N2 on 3rpv14); the same can happen on a server.

## Principle
Positive proof of completion, not evidence of failure. One release: a site upgrading directly from any older version must boot. Never delete data automatically except the existing unfinished-hook wipe.

## Details
Owner 2026-12-02 19:13. init-db.sh writes PGDATA/.statbus-init-complete as its last act. start-postgres.sh: PG_VERSION present and no marker -> start postgres socket-only, check the StatBus roles exist; yes -> write the marker and boot (pre-marker cluster); no -> refuse with an error naming ./sb install. ./sb install detects the refused state, wipes and re-initializes. Keep .statbus-init-incomplete handling. Works for servers (master) first; feat/k8s-prototype rebases on it.

## Depends on

## Acceptance
- [ ] A cluster killed during initdb refuses to start with an error naming ./sb install, and ./sb install brings it to a working database
- [ ] An existing database without the marker boots after upgrade and gains the marker
- [ ] A fresh install has the marker
- [ ] A new install killed after its roles exist but before the marker is not accepted as complete (the .statbus-init-incomplete handling catches it)

## Notes

For hibiscus (owner 2026-12-02 19:58): build on master; feat/k8s-prototype (3rpv14) rebases on it. Also FYI: e4wpqz harness fix landed on master as bb6eae09d.

Delegated 2026-12-02 21:16 to dromedary in statbus_a.
