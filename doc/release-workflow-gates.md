# Release workflow gates

This document explains how `./sb release prerelease`, `./sb release stable`, and `.githooks/pre-push` consult GitHub Actions workflow status as pre-flight gates, and how to add a new gate. For what each rung of the release proves, in order, and what a candidate may skip, read [release-ladder.md](release-ladder.md) first.

The layer a gate fires at follows one rule (STATBUS-199 D1, STATBUS-205): a workflow that fires on the COMMIT (master push / PR) gates the RC cut (`release prerelease` pre-flight) — the earliest possible signal; a workflow whose only automatic trigger is the RC TAG push itself cannot exist before the tag and gates `release stable` instead. Gating a tag-fired workflow at the cut is a deadlock: the pre-flight would demand runs that only the tag it refuses to cut can start.

## The pattern

A release gate is a check that a named GitHub Actions workflow has run successfully (or failed, or is pending, or has never run) at a specific commit SHA. The check returns a typed result that a pre-flight or hook step can branch on.

One generic function in `cli/internal/release/workflow_check.go` performs the check:

```go
result := release.CheckWorkflowAtCommit(release.WorkflowImages, sha)
switch result.Status {
case release.WorkflowCheckGreen:    // continue
case release.WorkflowCheckPending:  // tell operator to wait
case release.WorkflowCheckFailed:   // tell operator to fix or retry
case release.WorkflowCheckMissing:  // tell operator how to trigger it
case release.WorkflowCheckUnknown:  // GitHub API error; tell operator to retry
}
```

The generic workflow check has **any-green semantics**. Smoke and upgrade-arc scenario gates are stricter: each required scenario needs its own successful job mark. The LXD fault fleet runs without a subset selector and reports PASSED only after its complete checkpoint tree; stable promotion checks a successful `lxd-fleet.yaml` run at the RC commit, not scenario job marks in `comparison.tsv`. This trades per-scenario evidence inheritance for an honest whole-suite gate on each RC. A SUPERSEDED child is neutral to the orchestrator but concludes non-success and cannot satisfy stable promotion.

The LXD smoke and upgrade-arc stages in `release-fleet-orchestrator.yaml` make their dispatch decision per scenario with the same coverage evaluator their promotion gates use. They call `./sb release covered-subset` with their workflow identities and dispatch only the returned selectors. The LXD fault fleet instead always runs its entire checkpoint tree. The evaluator passes each full `Scenario{Name, Home}` to the one sensitivity matcher, which combines the broad checked policy with home-specific controller and own-script rules for the surviving scenario gates.

## The CI verdict ledger

`CheckWorkflowAtCommit` first reads the `ci-verdicts` branch with `git fetch`, and asks GitHub's REST API only when that branch holds no success for the workflow at the commit. The REST API has an hourly quota that a release cut once ran out of (HTTP 403); `git fetch` has none.

- **Writer:** `.github/workflows/ci-verdicts.yaml` runs on `workflow_run: completed` for every gated workflow and calls `.github/scripts/ci-verdict-record.sh`, which adds `verdicts/<sha>/<workflow file>@<run_id>.<attempt>.json` to the orphan branch `ci-verdicts`. `<sha>` is the commit the run exercised: the `exercised-sha=` marker for Fast Tests, `head_sha` otherwise. One file per run means writers finishing together never conflict; a refused push is rebuilt on the new branch tip.
- **Reader:** `cli/internal/release/verdict_ledger.go`. Only a success is taken from the ledger, since any-green makes it final; pending and failed are still asked of the REST API, which also sees a rerun in flight. `STATBUS_CI_VERDICTS=off` turns the ledger off.
- **A new gated workflow** is added to the `workflows:` list in `ci-verdicts.yaml`; `TestVerdictLedgerRecordsEveryGatedWorkflow_wn4xaa` keeps that list equal to the gated `Workflow*` constants.

## Naming convention

Every gate uses the same chain of names — workflow filename, Go constant, env-var bypass — derived from one canonical concept. **One concept, one name, consistently everywhere.** There is no "ci-" prefix on anything — the workflow directory already conveys CI, and per-workflow names should not duplicate that scope.

| Workflow file (`.github/workflows/*.yaml`) | Go constant (`release.*`) | Bypass env var | Gate layer |
|---|---|---|---|
| `images.yaml`            | `WorkflowImages`           | (no bypass — checked indirectly via `release.CheckAssets` / `release.CheckManifests` in `ValidateStableTag`) | `release prerelease` pre-flight + `verify-images` |
| `fast-tests.yaml`        | `WorkflowFastTests`        | `SKIP_FAST_TESTS=1`     | `release prerelease` pre-flight |
| `go-test.yaml`           | `WorkflowGoTest`           | `SKIP_GO_TEST=1`        | `release prerelease` pre-flight |
| `app_build_and_lint-workflow.yaml` | `WorkflowAppBuildLint` | `SKIP_APP_BUILD_LINT=1` | `release prerelease` pre-flight |
| `test-hardening.yaml`    | `WorkflowTestHardening`    | `SKIP_TEST_HARDENING=1` | `release stable` pre-flight (tag-fired, STATBUS-205) |
| `rc-speed-tests.yaml`    | `WorkflowRCSpeedTests`     | `SKIP_RC_SPEED_TESTS=1` | `release stable` pre-flight (tag-fired; import speed tests 400/401, 10wcf9) |
| `browser-specs.yaml`     | `WorkflowBrowserSpecs`     | `SKIP_BROWSER_SPECS=1`  | `release stable` pre-flight (per master push after Images on an LXD guest; read at the RC commit, w3ypj2) |
| `test-smoke.yaml`        | `WorkflowTestSmoke`        | `SKIP_TEST_INSTALL=1` (compatibility name) | `release stable` pre-flight, fixed two-scenario coverage domain |
| `lxd-fleet.yaml` | `WorkflowLXDFleet` | `SKIP_INSTALL_RECOVERY=1` (compatibility name) | `release stable` pre-flight (full RC suite) |
| `upgrade-arc-harness.yaml` | `WorkflowUpgradeArcHarness` | `SKIP_UPGRADE_ARCS=1` | `release stable` pre-flight (tag-fired; path-sensitive ride, STATBUS-199 D2) |

Workflow constants track filenames. Historical operator bypasses are retained for compatibility: `SKIP_INSTALL_RECOVERY=1` bypasses the LXD fault gate and `SKIP_TEST_INSTALL=1` bypasses LXD smoke.

## Where each gate fires

- **`images.yaml`** — pre-push hook (`./sb release verify-images <sha>`) gates the prerelease tag push. Also indirectly gates `./sb release stable` via `CheckAssets` / `CheckManifests` against ghcr.io.
- **`fast-tests.yaml`** — gates `./sb release prerelease` (runs in pre-flight; STATBUS-199 D1). Runs after Images on master pushes, plus `pull_request` and `workflow_dispatch`. Self-contained on the GHA runner: builds `sb`, brings up the full Docker stack, and runs `./dev.sh migrate-and-test fast` (the pg_regress fast suite, excluding the large 4xx/5xx import tests). Locally, `./dev.sh continous-integration-test` runs the equivalent fast SQL suite.
- **`go-test.yaml`** — gates `./sb release prerelease` (runs in pre-flight; STATBUS-199 D1). Triggers on every `master` push plus `pull_request` plus `workflow_dispatch`. Pure Go, no Docker: runs `go vet ./...` then `go test ./...` in `cli/` (the CLI's ~44 unit-test files across `cli/cmd` + `cli/internal`, including the upgrade/recovery self-heal suite). Closes the gap where a Go-layer regression could land silently red on master: neither `images.yaml` nor `fast-tests.yaml` runs `go test` (`fast-tests` is the pg_regress suite only).
- **`test-hardening.yaml`** — gates `./sb release stable` (runs in pre-flight). Triggers ONLY on prerelease tag push (`v*-rc.*`) plus `workflow_dispatch` — no run can exist before the RC tag, so it cannot gate the cut (STATBUS-205).
- **`test-smoke.yaml`** — dispatch-only two-entry matrix for `0-happy-install` and `0-happy-upgrade`. The orchestrator passes only uncovered selectors, at most once. Stable promotion evaluates both home-qualified Smoke marks independently; same-name Fleet marks do not substitute because the wrappers and dependencies differ.
- **`lxd-fleet.yaml`** — gates `./sb release stable` as one complete LXD fault-suite run at the RC commit. Its `lxd-fleet-comparison` artifact (`comparison.tsv`, `fleet-status.txt`) diagnoses individual scenarios and supersession; it is not an API-backed matrix of successful scenario jobs. Its forks claim host slots and take part in the candidate-scoped marker model shared with smoke and arcs (`ops/lxd-fleet/admission.sh`). Before ramping it waits only for a DIFFERENT candidate (or a hardening pass) to leave the box, not for the same candidate's smoke or arcs (`fleet-busy.sh`, 20 minutes bounded).

## Paid fleet queue operations

The paid workflow set for admission is `test-smoke.yaml` and `upgrade-arc-harness.yaml`. Both use the native `hetzner-vm-fleet` concurrency group (historical name; every job of both now runs on the LXD host) with `cancel-in-progress: false` and `queue: max`. `lxd-fleet.yaml` has its own `lxd-fork-fleet` group so faults and arcs of one candidate run at the same time; the orchestrator dispatches both after the dev canary. All three resolve the named `statbus-lxd-fleet` host through hcloud (ramp job only for smoke and arcs). Each `run-arc` job keeps its `${{ matrix.scenario }}` name, which is the per-arc gate mark.

STATBUS-350 Option A has two repository-owned safety layers around that native scheduler boundary. The orchestrator dispatcher refuses an ordinary dispatch when the group API reports any valid active member. This check is intentionally not claimed to be atomic. If the group becomes occupied between check and dispatch, the child waits under GitHub's native queue. The dispatcher reports the ordered owner/waiters and keeps polling. It never calls `gh run cancel` automatically.

For only these two VM workflows, the dispatcher adds `orchestrator-run-id`. A shared local action runs immediately after checkout in the first cheap job. Before any VM provisioning or upgrade-arc fixture mutation, it requires that the named parent is still the in-progress `release-fleet-orchestrator.yaml` run, from either the tag push or a manual re-dispatch, at the child's exact SHA, and that the child tag is still the newest RC. A stale queued orchestrator child therefore fails before spending money. Direct manual dispatches leave the input blank, bypass this age check, and remain deliberate.

Inspect the ordered owner and waiters with:

```bash
gh api repos/statisticsnorway/statbus/actions/concurrency_groups/hetzner-vm-fleet \
  --jq '.group_members | to_entries[] | {order:(.key + 1),id:.value.run_id,name:.value.run_name,status:.value.status,url:.value.run_html_url}'
```

The array order identifies owner then waiters, but this endpoint does not supply an explicit queue-position field. If an operator deliberately decides to cancel a run, select it by exact ID and re-check it first:

```bash
gh run cancel <pending-id>
```

GitHub's cancel endpoint has no pending-only precondition. A run observed pending can become active before cancellation is processed. Never automate this cancellation or use a bulk-cancel command. Cancelling an active owner can interrupt VM cleanup.

The pre-flight in `cli/cmd/release/release.go` runs each gate independently — each can be SKIP-bypassed individually for surgical operator control.

## Adding a new gate

To add a workflow gate (call it `test-X.yaml`):

1. Create `.github/workflows/test-X.yaml` triggered on `tags: ['v*-rc.*']` + `workflow_dispatch`. Workflow exits 0 on success, non-zero otherwise.
2. Add a constant in `cli/internal/release/workflow_check.go`:
   ```go
   const WorkflowTestX = "test-x.yaml"
   ```
3. Add a pre-flight gate in `releaseStableCmd.RunE` in `cli/cmd/release/release.go` at the correct trigger layer. Include the `SKIP_TEST_X=1` bypass when approved.
4. Add the workflow's `name:` to the `workflows:` list in `.github/workflows/ci-verdicts.yaml`, so its results reach the verdict ledger.
5. Update the table in this document.

That is the entire surface. No new functions, no new types, no new error-message catalog — the generic helper provides all of them.

## Why the pre-push hook only checks ci-images

The pre-push hook gates the prerelease tag push. Tag-dependent release evidence cannot gate the cut that creates its tag, so it is checked at stable promotion instead.

- **Pre-push hook**: only checks workflows that have already run by the time the tag exists (i.e., master-push-triggered ones — currently just ci-images).
- **`./sb release stable` pre-flight**: checks workflows that run on prerelease tag push. The operator runs `./sb release stable` after the prerelease has had time to complete its workflows; if a workflow is still pending, the gate prints "wait then retry."

## SKIP env vars are not lockable

A SKIP env var is an explicit operator bypass for emergencies (unforeseen circumstances, time pressure, Hetzner outage, etc.). It logs loudly in the pre-flight transcript so the bypass is visible. There is intentionally no way to disable the bypass — when the situation calls for it, the operator needs the escape valve. Each gate has its own SKIP var so a bypass is surgical (one gate, not all of them).
