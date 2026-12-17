---
id: 0edbym
title: "k8s: a path for new statbus-upgrader frame images to reach sites"
state: todo
type: feature
priority: ""
assignee: []
labels: []
rank: "zzzzzzzzzzzz"
created: 2026-12-17
updated: 2026-12-17
parent: "3rpv14"
---

## Goal
A Kubernetes site gets a new statbus-upgrader frame image without a hand edit, as a server gets a new unit file

## Purpose
The frame image is tagged by its own version in the site values and nothing changes it after install, so its OS packages never get patched

## Principle
Mirror the server: the unit file arrives with a release and sb install applies it; on k8s the release's upgrade writes the frame version into the site repository

## Details
doc/design/k8s-host-pod.md Names: the image changes only when the frame changes. Raised with the owner 2026-12-17 (security releases).

## Depends on

## Acceptance
- [ ] An upgrade to a release with a newer frame version leaves the upgrader pod on the new frame image, proven on argo and flux

## Notes
