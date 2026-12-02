---
id: ph25an
title: "cross-spawn 7.1 in the app's dev tools (CVE-2026-137199)"
state: "done"
type: bug
priority: ""
assignee: ["jcode-a"]
labels: []
group: ""
rank: "zzzzzzzzzzzo"
created: 2026-12-01
updated: 2026-12-01
model: "claude-opus-5-5"
branch: "review/ph25an-cross-spawn"
worktree: "/Users/jhf/ssb/statbus_a"
done_at: "2026-12-01T19:20"
---

## Goal
The app's dependency tree uses cross-spawn 7.1.2 or later, so Dependabot reports no open alert for it.

## Purpose
cross-spawn 7.0.x allows command injection on Windows when spawning batch files (CVE-2026-137199); it reaches us only through ESLint and eslint-config-next, so the risk is to anyone building on Windows, and the alert keeps a critical flag on master.

## Principle
Raise cross-spawn through a pnpm override in app/package.json, nothing else; app behaviour does not change.

## Details
Dependabot alert: https://github.com/statisticsnorway/statbus/security/dependabot/734 (cross-spawn >= 7.0.0 < 7.1.0, patched 7.1.0; latest 7.1.2). Path: app/pnpm-lock.yaml, development scope, via eslint 9.39.5 and eslint-config-next 16.4.5. Node via fnm (eval "$(fnm env)" && cd app && fnm use), pnpm from Corepack.

## Depends on

## Acceptance
- [x] pnpm why cross-spawn in app/ lists only 7.1.2 or later, and pnpm run lint, tsc, test and build pass
- [x] After the push to master, the GitHub alert for cross-spawn is closed as fixed; recorded here

## Notes


check 1: pnpm why cross-spawn: only 7.1.2; lint, tsc, test, build all pass (tmp/test-ph25an.log); branch review/ph25an-cross-spawn pushed
Landed 64d7f4fbe on master (cherry-picked onto aba0eb1fc; branch CI app build & lint success). Goes in rc.04.
check 2: GitHub alert https://github.com/statisticsnorway/statbus/security/dependabot/734 state 'fixed' at 19:20, after 64d7f4fbe reached master.
## History
- 2026-12-01T18:14 todo -> doing/active (take)
- 2026-12-01T19:20 doing/active -> done (done); was doing_since: 2026-12-01T18:14
