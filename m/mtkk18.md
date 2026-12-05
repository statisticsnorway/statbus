---
id: mtkk18
title: "Live-DB Go tests rewrite the shared repo's git config"
state: "done"
type: feature
priority: ""
assignee: ["duckling"]
labels: []
group: ""
rank: "zzzzzzzzzzzc"
created: 2026-12-03
updated: 2026-12-03
model: "claude-opus-5-5"
branch: "upgrade-actor"
worktree: "/Users/jhf/ssb/statbus_d"
done_at: "2026-12-03T13:04"
---

## Goal
Running the live-database Go tests leaves the developer's repository git config unchanged.

## Purpose
A test run must not change settings that every checkout shares, or signature checks fail in checkouts the test never touched.

## Principle
Verification passes the signer file per command (git -c gpg.ssh.allowedSignersFile=... verify-commit), as install.go does; nothing persists into a config that other checkouts share. Red then green.

## Details
cli/internal/upgrade/service.go ~5592 ran 'git config gpg.ssh.allowedSignersFile <tmp>' in projDir. cli/internal/livedbtest/fixture.go makes projectDir with 'git worktree add', and a worktree's git config writes the common .git/config. Incident 2026-12-03 12:12: a live-db run pointed ~/ssb/statbus_test/.git/config at a deleted scratch file, verify-commit failed in every worktree and the rc.05 release check refused HEAD as unsigned; repaired by hand with git config --local --unset gpg.ssh.allowedSignersFile.

## Depends on

## Acceptance
- [x] After the live-db Go tests run, git config --local --get gpg.ssh.allowedSignersFile in the main checkout is unset and git verify-commit HEAD still passes

## Notes

check 1: Branch mtkk18-signer-config 607f7c2ea (cherry-picked onto upgrade-actor as 5d6ac3426). Red: the new TestDaemonLoadingSignersLeavesTheSharedGitConfigAlone failed with the shared config naming the scratch allowed-signers file. Green after the fix. Full ./dev.sh test-livedb live=0; afterwards git config --local --get gpg.ssh.allowedSignersFile is empty, and git verify-commit HEAD gives Good in statbus_d and statbus_test. Not pushed.


Reviewed by hibiscus: every verifier passes the signer file per command (service verifyCommitSignature -c, install.go, upgrade.go); only release.go's developer-side verify-commit uses local config, by design. Cherry-picked onto master as 178d29677; go test ./internal/upgrade (TestDaemon*/Compose) ok 56s. Pushed 14:02.
landed 178d296 on master 2026-12-03: upgrade: the service passes its signer file to git per command (mtkk18)
CI: 178d29677's own Go Test was superseded (cancelled); at 311ceef8a (contains it) Go Test run 47122565601 has cli/internal/upgrade ok (139s); that run's only failure is cli/cmd concurrency test from ey4h3k, unrelated.
## History
- 2026-12-03T13:04 todo -> doing/active (take with ac9968)
- 2026-12-03T13:04 doing/active -> done (done); was doing_since: 2026-12-03T13:04; doing_with: ac9968
