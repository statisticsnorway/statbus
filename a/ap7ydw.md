---
id: ap7ydw
title: "Support bundle captures the upgrader's journal"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzw"
created: 2026-12-04
updated: 2026-12-04
---

## Goal
A support bundle from a server includes the last lines of the upgrader user unit's journal (statbus-upgrader@USER), not an empty section.

## Purpose
bundleJournalctlBody (cli/internal/upgrade/bundle.go) runs journalctl -u statbus-upgrader -u statbus-upgrade without --user or an @ pattern; on servers the upgrader is the user unit statbus-upgrader@USER.service, so the section very likely matches nothing. Reported by snail 2026-12-04; confirmed by reading the code, not yet on a host.

## Principle
Use the same unit selection as install.go's journal hints (--user -u 'statbus-upgrader@*' -u 'statbus-upgrade@*'); prove on a real guest; no new fallback paths.

## Details
install_journal_test.go already asserts the --user/@ form for install's journal tail; reuse its helper if one exists.

## Depends on

## Acceptance
- [ ] A Go test asserts the bundle's journalctl arguments select the user template units, failing before the change
- [ ] A bundle taken on a guest running the per-commit image shows upgrader journal lines

## Notes
