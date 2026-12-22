---
id: xnyajz
title: "k8s KilledForMemory reports the current run's start, as on a server"
state: todo
type: feature
priority: "medium"
assignee: []
labels: []
rank: "zzzzzzzzzzzu"
created: 2026-12-21
updated: 2026-12-21
parent: "3rpv14"
---

## Goal
On Kubernetes, a migration's memory-kill check tells a restart during the migration from a kill, as it does on a server.

## Purpose
af1ykw (87f2b30e8) found GitRuntime returns the killed run's StartedAt (lastState) where the server returns the current start, so the 'restarted during the migration' note never fires on k8s.

## Principle
Kubernetes mirrors the server: same meaning of StartedAt; fix in GitRuntime, red then green in the contract table.

## Details
cli/internal/k8s/runtime.go KilledForMemory; contract case in cli/internal/upgrade/runtimecontract (drift 3); server meaning in dockerRuntime.KilledForMemory.

## Depends on

## Acceptance
- [ ] Contract table: KilledForMemory StartedAt has one meaning on both runtimes, no Differs entry (red before, green after)

## Notes
