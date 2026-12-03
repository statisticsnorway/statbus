---
id: mtkk18
title: "Live-DB Go tests rewrite the shared repo's git config"
state: todo
type: feature
priority: ""
assignee: []
labels: []
group: ""
rank: "zzzzzzzzzzzy"
created: 2026-12-03
updated: 2026-12-03
---

## Goal
Running the live-database Go tests leaves the developer's repository git config unchanged.

## Purpose
At 12:12 a live-db test run set gpg.ssh.allowedSignersFile in ~/ssb/statbus_test/.git/config to a deleted scratch path, so git verify-commit failed for every worktree and the rc.05 release check refused HEAD as unsigned.

## Principle
Verification passes the signer file per command (git -c gpg.ssh.allowedSignersFile=... verify-commit), as install.go does; nothing persists into a config that other checkouts share. Red then green.

## Details
cli/internal/upgrade/service.go ~5592 runs 'git config gpg.ssh.allowedSignersFile <tmp>' in projDir. cli/internal/livedbtest/fixture.go makes projectDir with 'git worktree add', and a worktree's git config writes the common .git/config. Repaired by hand: git config --local --unset gpg.ssh.allowedSignersFile.

## Depends on

## Acceptance
- [ ] After the live-db Go tests run, git config --local --get gpg.ssh.allowedSignersFile in the main checkout is unset and git verify-commit HEAD still passes

## Notes
