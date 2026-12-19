---
id: w3ypj2
title: "The app has a Playwright setup that tasks' browser checks run on"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
rank: "zzzzzzzzzzte"
created: 2026-11-28
updated: 2026-11-28
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-19T01:16"
---

## Goal
app/ has a Playwright config, sign-in fixture and specs, run by a pnpm script and CI, so a browser check is a committed spec.

## Purpose
x9v924, 2tsdqp check 6, 3y64xw check 3 and ppvxg2 ask for Playwright tests, but the project has none; agents write throwaway tmp/ scripts that are never rerun.

## Principle
One setup: @playwright/test as an app dev dependency, specs under app/tests/e2e, a fixture signing in a seeded test user, assertions on data-* attributes; no secrets in the repo.

## Details
Shape to follow: ~/ssb/statbus_test/tmp/ppvxg2-reports-map-selftest.mjs (Hibiscus). @playwright/test is only a peer entry in pnpm-lock; browsers are cached in ~/Library/Caches/ms-playwright.

## Depends on

## Acceptance
- [x] pnpm run test:e2e runs a committed spec that signs in and opens Import against local dev
- [x] The e2e specs run on an LXD instance installed from the commit's own image, with the e2e admin account seeded there (no secret in the repo), as a job that runs concurrently with the other LXD tests and Fast Tests.
- [x] That job runs on every push to master and on dispatch for any branch; its SHA-attributed status shows on the commit, and a failing spec keeps its Playwright trace and screenshots as an artifact.
- [x] The release-candidate gate requires the job green for the candidate SHA; a deliberately failing spec blocks the candidate (run IDs red and green recorded).

## Questions
- 2026-11-29T01:20 question 1 by rabbit to jhf:
  Which slot should CI run the browser specs (app/tests/e2e) against: a fresh database started inside the CI job, or a standing test slot such as statbus_test? The specs need a running app, PostgREST and the e2e admin account.
  answered 2026-12-18T18:45 by jhf:
    I think it should work integrated with our LXD tests, so that it gets a suitable instance. And can run concurrently with other tests.Only for release gate or also for CI?

## Notes


landed 295c3e5 on master 2026-11-28: app: one press of Continue creates one import job; the app has a Playwright…
check 1: 295c3e524: app/playwright.config.ts, tests/e2e/fixtures.ts (sign-in as e2e.admin@statbus.org, password from a file outside the repo), pnpm run test:e2e. The x9v924 spec signs in, opens Import > Establishments and passes against local dev (tmp/test-x9v924-green.log: 1 passed, 12.0s).
landed 040f051 on master 2026-11-28: test(e2e): fixtures open the Establishments import once the form is live, and…
landed 5655032 on master 2026-11-29: test(e2e): specs delete their import jobs whether they pass or fail, and no…
shipped in v2026.12.0 (295c3e5)
Owner 2026-12-18 (answer 1): the browser specs run integrated with the LXD tests, each run on its own suitable instance, concurrently with other tests. Owner asked: release gate only, or CI too? hibiscus: both. On each push to master the specs run as their own job once the per-commit image exists, on an LXD instance installed from that image; Fast Tests does not wait for it, so per-push feedback stays fast, and an import or UI regression shows on the commit that caused it, not first at the candidate. The RC gate requires that job green for the candidate SHA. Branches can dispatch it before merge.
landed 67d4818 on master 2026-12-18: ci: browser specs run on an LXD guest installed from each master commit…
landed 68ae5c0 on master 2026-12-18: ci: browser specs reach the guest's database through ./sb psql (w3ypj2)
landed 07c1eca on master 2026-12-18: ci: Browser Specs runs on dispatch only until green on a fresh instance (w3ypj2)
landed cb90078 on master 2026-12-18: ci: the browser specs' guest holds Norway's BRREG selection, as a slot does…
landed b6f3513 on master 2026-12-18: test(e2e): the identifier value-rule spec makes its e2e_rule_ident type when…
landed c6b068f on master 2026-12-18: test(e2e): specs run on the shipped image and any dataset (w3ypj2)
landed 95ee6be on master 2026-12-18: test(e2e): map legs get their region a point, Customize expects the instance's…
blossom: Browser Specs on LXD. Commits 67d48186e (workflow, run-e2e.sh, gate), 68ae5c05c (sb psql shim), cb90078be (Norway BRREG selection), b6f351371/c6b068f73/95ee6be18/02bb39f1b (specs from instance data, map hook opt-in statbus.testHooks, races), ac74b2f21 (fork apt fallback: mirrors.edge.kernel.org unreachable failed 50439105668 a1 and 50443979892 a1), 655b5f515 (per-push on, gate test). Runs: 50420493191 37/27, 50430936977 46/17, 50435834385 60/3, 50439105668a2 60/3, GREEN 50443979892a2 @02bb39f1b 63 passed 3 skipped. Findings: 3 specs skip on a fresh instance (no turnover-summed LU with own turnover, no tagged upgrade, no completed scheduled upgrade); Norway sample regions have no lat/long.
check 2: browser-specs.yaml runs on every master push after Images (workflow_run); run 50451132651 green at 1656fec9d, run-name carries exercised-sha so the verdict is filed under the tested commit
check 3: test/install-recovery/lxd/run-e2e.sh: guest installed from the commit's per-commit images on the shared LXD fleet host, own e2e-base prefix, one admission slot, fleet-busy does not wait on it (concurrent with fleet jobs and Fast Tests); e2e admin seeded with a password generated in the job (never committed). Green 50451132651
check 4: per push + workflow_dispatch any branch; red 50448541334 on throwaway branch 04325ff39 kept trace+screenshots as artifact browser-specs-50448541334-1; green 50451132651 @1656fec9d
check 5: ./sb release stable: checkStableWorkflowGate(WorkflowBrowserSpecs) at the RC commit; TestStableRequiresBrowserSpecsGreen_w3ypj2 (655b5f515) shows only green passes, failed/missing/pending refuse, red without the gate line (tmp/w3ypj2-gate-red.log). Runs: red 50448541334, green 50451132651
Done by blossom: green per-push 50451132651 @1656fec9d (63 passed, 3 skipped by stated data conditions). Fork apt fallback ac74b2f21.
Closing findings (blossom, 2026-12-19): 3 specs skip on a fresh instance by their own data conditions (a legal unit with own and summed turnover, a tagged upgrade, a completed scheduled upgrade), so CI does not exercise them; the Norway sample regions have no latitude/longitude; a per-push run takes 25-30 min and keeps the Hetzner fleet box awake (reaper waits 3 h idle).
landed 02bb39f on master 2026-12-18: test(e2e): wait for hydrated links and read a live menu in one attempt; keep…
landed ac74b2f on master 2026-12-18: harness: a fork's package index falls back to the Ubuntu archive over IPv4 when…
landed 655b5f5 on master 2026-12-19: ci: Browser Specs runs on every master push again; stable's gate on it is tested…
landed 1656fec on master 2026-12-19: test(e2e): the Reports view toggle is pressed once its link carries the measure…
Fleet host key fix 63c64f5f1: when the fleet box was recreated at the same address, up.sh kept the old host key, its readiness loop failed at key exchange, and CrowdSec banned the operator's address (187.251.114.247) for 4 h. Lifted the ban via niue (cscli decisions delete). up.sh now records the trusted server ID in ~/.ssh/statbus-lxd-fleet.server-id and forgets the address's key when the ID changes. Red: stale key gave 'Host key verification failed' (exit 255). Green: with the stale key planted, up.sh exit 0, new ID 181765832 recorded, stale key gone. Logs in statbus_b/tmp/fleet-hostkey/.
Owner 2026-12-19: script output must be relatable to what an operator knows (the guide's Setup step is setup.sh). Done: aab9bfa91 makes the test server's security setup silent when already done and words its deferral warning plainly; 0fce7b2f3 derives the image architecture from the server type. Proposal: ops/lxd-fleet/harden-host.sh repeats three of setup.sh's stages (ssh-hardening, auto-updates, security-tools). Run setup.sh --only-stages on the test server instead, adding only what LXD needs (the lxdbr0 firewall rules), so the test server prints the same stage lines an operator sees.
## History
- 2026-11-28T22:24 todo -> doing/active (take)
- 2026-11-29T01:20 doing/active -> doing/asked (ask)
- 2026-12-17T20:58 handed to hibiscus: rabbit's session went silent (last seen 2026-12-09 09:22)
- 2026-12-18T18:45 answered asked, by jhf, for rabbit (doing/asked -> doing/active):
  > Which slot should CI run the browser specs (app/tests/e2e) against: a fresh database started inside the CI job, or a standing test slot such as statbus_test? The specs need a running app, PostgREST and the e2e admin account.
  I think it should work integrated with our LXD tests, so that it gets a suitable instance. And can run concurrently with other tests.Only for release gate or also for CI?
- 2026-12-18T18:45 answer 1 not delivered to rabbit: rabbit's jcode session session_rabbit_1789590936166_e926c620c330d5e5 is closed
- 2026-12-18T18:45 answer 1 delivered to hibiscus (session_hibiscus_1793348926173_ffff8733f4ad20e1): jcode daemon 87753 at /Users/jhf/ssb/.jcode/runtime/jcode.sock
- 2026-12-18T18:45 answer 1 acknowledged by hibiscus
- 2026-12-18T18:46 answer 1 in progress by hibiscus: hug task note w3ypj2 "Owner 2026-12-18 (answer 1): the browser specs run integrated with the LXD tests, each run on its own suitable instance…"
- 2026-12-18T19:36 handed to hibiscus: blossom's session went silent (last seen 2026-12-04 14:51)
- 2026-12-19T01:16 doing/active -> done (done); was doing_since: 2026-11-28T22:24
