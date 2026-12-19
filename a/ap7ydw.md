---
id: ap7ydw
title: "Support bundle captures the upgrader's journal"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzvs"
created: 2026-12-04
updated: 2026-12-04
model: "claude-opus-4-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-17T23:04"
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
- [x] A Go test asserts the bundle's journalctl arguments select the user template units, failing before the change
- [x] A bundle taken on a guest running the per-commit image shows upgrader journal lines

## Notes

snail 2026-12-04 (0wf7wx, branch feat/k8s-prototype, unpushed 1d10de3f6): sb's upgrader-unit operations now go through cli/internal/upgradermanager (Systemd on a server, Supervisor in a k8s pod). The bundle's journal section was left calling journalctl directly; the fix here can read through upgradermanager.ForThisHost().Journal once that lands, which also covers the pod (no journalctl there). Sequence: do ap7ydw after 0wf7wx's upgradermanager reaches master, or fix the --user/@ selection now and switch later.


check 1: 1b1d98070 TestBundleJournalctlSelectsUserTemplateUnits (journalctl shim): red before ('ARGS -u statbus-upgrader -u statbus-upgrade -n 200 --no-pager'), green after ('--user -u statbus-upgrader@* -u statbus-upgrade@*')
check 2: Guest manual-apbundle (A=470670e3 held at ROLLBACK_SCHEMA_FLOOR_FAILED by f09c0b7a): ./sb support gather journal section read '-- No entries --' (statbus_b tmp/ap7ydw-red-guest.txt). Per-commit sb from ghcr statbus-sb:1b1d9807 (worktree at 1b1d9807, same user journal): section shows statbus-upgrader-statbus[1813] lines (tmp/ap7ydw-green-guest.txt)
landed 1b1d980 on master 2026-12-17: bundle: read the upgrader's user template units' journal (ap7ydw)
Pod part done by snail on feat/k8s-prototype 7ba3a9f20: the journal is one section, the last in ServiceSections (upgrade.UpgraderJournalTitle). dockerRuntime reads journalctl; GitRuntime reads the supervisor journal (supervisor.JournalPath), redacted with upgrade.RedactInlineSecrets. Tests red first (tmp/journal-section-red.log), go test green. Box proof comes with the next happy-upgrade gate. Lands on master with the k8s merge.
## History
- 2026-12-17T20:31 todo -> doing/active (take)
- 2026-12-17T20:38 doing/active -> doing/review (review: piglet ticked the last own check)
- 2026-12-17T20:38 review 1 not delivered to rabbit: no jcode session named rabbit works in /Users/jhf/ssb/statbus_test
- 2026-12-17T20:58 handed to hibiscus: piglet's session went silent (last seen 2026-12-09 18:54)
- 2026-12-17T23:04 doing/review -> done (done); was doing_since: 2026-12-17T20:31; review_by: rabbit; review_since: 2026-12-17T20:38
