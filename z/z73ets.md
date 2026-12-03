---
id: z73ets
title: "images.yaml: retry seed index verify after publish (ghcr lag)"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzc"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
The seed index publish step tolerates ghcr's read-after-write lag, so a just-PUT index is verified, not reported missing.

## Purpose
Runs 47066309070 and 47066342085 failed at 08:41:00 with 'statbus-seed:<tag>: not found' 1.4 s after a successful PUT; the tags existed moments later. False red builds stall gates.

## Principle
Bounded retry like the pull retries (2ef1644d7, e2601c982); a real absence still fails clearly.

## Details
images.yaml:710, imagetools inspect after curl -f PUT. Found by calf on feat/k8s-prototype. For hibiscus, on master.

## Depends on

## Acceptance
- [ ] The verify retries with a bounded backoff and fails with the tag and attempts when the index never appears

## Notes

Same area, another transient: run 47103903432 (2026-12-03 12:16, test/c1b7dx-happy) arm64 app job failed in buildx setup: Head registry-1.docker.io/v2/moby/buildkit/manifests/buildx-stable-1 -> auth.docker.io unreachable. Rerun of the failed job was green. A bounded retry of the buildx setup would cover it.
