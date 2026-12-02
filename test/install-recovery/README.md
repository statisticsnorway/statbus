# Install Recovery Test Harness

> **Read first: [The only way to know if install and upgrade work is to run them](../../doc/install-upgrade-testing.md).**
> You cannot reason out whether these paths work. Commit → push → build the per-commit image → run the scenario on the LXD host → observe → iterate. Offline selftests can run before a push; the actual install and upgrade proofs require published images.

End-to-end regression tests for the install ladder's recovery surface. Every run, manual or release, uses the shared LXD fleet host (`statbus-lxd-fleet`, ramped on demand by `ops/lxd-fleet/up.sh`): `./dev.sh test-install-recovery` forks each scenario from its checkpoint there, as the release fault gate does. A standalone Hetzner server is the operator's choice in `ops/manual-box.sh` (a real VM), and `ops/bench-box.sh` measures speed on its own production-sized server.

## Discovery is interactive, confirmation is scripted

When a behaviour is new or a scripted run fails, fork a guest and drive the steps one at a time, observing each, before writing or re-running a script. A scripted scenario confirms what the hand-driven run already showed. A hand-driven guest is one command:

```bash
ops/lxd-fleet/guest.sh up probe --candidate <label>   # fork the candidate's installed checkpoint
ops/lxd-fleet/guest.sh up probe --pristine            # or a stock Ubuntu 26.04 box (ubuntu + your keys)
ops/lxd-fleet/guest.sh enter probe                    # shell (statbus on a fork, ubuntu on pristine)
ops/lxd-fleet/guest.sh stop probe                     # between steps: frees the host slot
ops/lxd-fleet/guest.sh down probe                     # remove it
```

`<label>` is a release tag or a commit's 8-hex label. `./dev.sh test-install-recovery 0-happy-install` at that commit builds the checkpoint a manual fork starts from (`mr-base-<label>-installed-<label>-standalone`); `--base <instance>` forks any other base's `checkpoint` snapshot. `up` prints the `ssh -J` command that enters a pristine guest from your own machine. Guests are named `manual-<name>` and labelled `user.statbus.purpose=manual-guest`; `guest.sh` acts on nothing else.

## Cost and prerequisites

Runs use the one on-demand LXD host (Hetzner ccx33). `HCLOUD_TOKEN` in `.env.credentials` (or the file named by `STATBUS_CREDENTIALS_FILE`) lets `ops/lxd-fleet/up.sh` find or ramp it; SSH as root to it with the operator key. Nothing else is rented, so a run needs no Hetzner address of its own.

The host is shared with the release fleet, smoke, arcs and other people's manual runs. Each guest holds one admission slot (`ops/lxd-fleet/admission.sh`, `LXD_HOST_SLOTS=8`, plus pool room), so a run waits while the host is full. A manual run keeps its own namespace: forks `mr-<label>-<scenario>` and checkpoints `mr-base-<label>-*`, never the fleet's `s2-*`/`s2-base-*`, and its prune touches only older `mr-base-*` bases. It holds its own marker in `/root/fleet-active` while it runs.

A RUNNING guest blocks every fleet run unless it is the candidate's own (`s2-<tag>-*`, `s2-base-<tag>-*`) or a `guest.sh` guest (`manual-*`): the fleet's drain (`ops/lxd-fleet/fleet-busy.sh`) counts any other running guest as another candidate on the box, waits 20 minutes and fails (fleet 47036586201 failed so behind a hand-made `ayq66p-initdb-0451`). Make hand-driven guests with `guest.sh`, not bare `lxc launch`/`lxc copy`; stop any guest between steps and delete it when done. A stopped guest does not block, but its disk still counts toward the pool's 20 GiB install floor.

The guests are **Ubuntu 26.04 LTS**. Exactly one scenario, `0-happy-upgrade`, explicitly uses **Ubuntu 24.04 LTS** to
prove that a box running the fleet's OS can upgrade from the previous release to
the candidate. Scenarios must not add further OS overrides without deliberately changing this
two-version coverage contract.

```bash
./dev.sh test-install-recovery 0-happy-install    # installs HEAD; leaves its installed checkpoint
./dev.sh test-install-recovery                    # all default scenarios
./dev.sh test-install-recovery 2-preswap          # all scenarios in a phase (phase prefix)
./dev.sh test-install-recovery bool-text          # by slug fragment
./dev.sh test-install-recovery --list             # show available
./dev.sh test-install-recovery --keep-vm 5-install-seed-on-populated   # leave a failed guest for inspection
```

The happy baselines (`0-happy-install`, `0-happy-upgrade`) run through `lxd/run-smoke.sh`; every other selected scenario is a fork through `lxd/run-forks.sh`, which builds any checkpoint it is missing (the hardened base first). TO is HEAD (its release tag, or the commit, installed with `install.sh --commit`); FROM is `--from`, else for a commit the newest release merged into HEAD. Logs: `tmp/install-recovery-<slug>.log` for a happy baseline, `tmp/install-recovery-lxd-<UTC stamp>/` (`comparison.tsv`, `run-forks.log`, the per-scenario logs) for forks.

**Prerequisite: CI images must exist on ghcr.io.** Each scenario installs StatBus by pulling `statbus-*:<commit_short>` images from ghcr.io. If the target commit's images have not been built and pushed by CI, the install fails with a pull error. Only run the harness against a commit whose images are green on ghcr.

**Battery freeze window (standing rule).** While a battery or arc run is in flight, no commits to scenario or arc files may land — the run's SHA is the tested SHA, and a mid-run commit makes the result unattributable. Land scenario changes BEFORE dispatching a run or BETWEEN runs, never during one. (Adopted from the STATBUS-044 campaign, where a mid-run board commit twice embedded untested code in the uploaded binary.)

## What every scenario proves (the one goal, in plain words)

Operators of StatBus have exactly one recovery lever: re-run `./sb install`. They never run custom commands. So every scenario in this harness proves the same single thing:

> **If the machine dies at a specific dangerous moment during an install or upgrade, then re-running `./sb install` — and nothing else — must bring the system back to a coherent state, with all data intact.**

Each scenario picks one such moment (the machine is killed mid-backup, mid-git-checkout, mid-binary-swap, mid-migration, mid-rollback, …), then checks that the plain operator re-run recovers. Read each scenario as: **"die HERE → the operator's re-run must end up THERE (a named terminal state) with data intact."** The internal codes (C3, R5, "Fix 11", inject-class names) are grounding for the engineer; the goal above is what the test is *for*.

## Why this exists

In a single session (rc.04 → rc.12), eleven recovery-related bugs shipped because we had no end-to-end test for the install ladder against deliberately wedged systems. The most embarrassing was Fix 11: a one-character `(...)::text` cast in `checkSessionsClean` that silently broke the function for three RCs (rc.09 / rc.10 / rc.11) — only caught because rune's wedged install kept failing.

A working install should pass the applicable default fault suite. A regression that re-introduces any of fixes 6/7/8/9/10/11 should fail the corresponding scenario after bootstrap.

The manual runner writes its logs (above) and a local `tmp/install-recovery-test-passed-sha` stamp. That stamp is **not** the release gate. Stable promotion checks the whole successful LXD workflow at the candidate commit.

## Architecture

```
test/install-recovery/
├── README.md                — this file
├── lib/
│   ├── lxd-backend.sh       — the LXD guest backend every run uses (forks, checkpoints)
│   ├── vm-bootstrap.sh      — scenario helpers; lxd/run-*.sh put lxd-backend.sh in its place
│   ├── wedge-helpers.sh     — simulate_* primitives (one per failure mode)
│   └── assertions.sh        — assert_* helpers (health, upgrade row, systemd, etc.)
├── lxd/                     — run-smoke.sh, run-forks.sh, run-arcs.sh: the LXD drivers
├── scenarios/
│   └── NN-name.sh           — one scenario per file, individually runnable
└── run.sh                   — dispatcher (selection, then the LXD drivers)
```

Every run forks isolated guests from candidate-pinned checkpoints on the one LXD host: the release gate under `s2-*`, a manual `./dev.sh test-install-recovery` run under `mr-*`, hand-driven guests under `manual-*`.

## Scenario catalogue (16 scenarios; retired rows kept as supersession records)

Every entry leads with its **plain goal** — read it as **die HERE → the operator's `./sb install` re-run must end at THIS terminal state, data intact.** The goal is what the test is *for*; the *Grounding* column is the mechanism (inject site, C-class, the fix it guards) for the engineer. The full per-scenario detail lives in each `scenarios/<slug>.sh` header. The **phase prefix** says *when* in the timeline the wedge lands: `0` happy · `1-boot` pre-READY/startup · `2-preswap` before the binary+migration swap · `3-postswap` after the swap (migrate/restart/resume) · `4-rollback` during the built-in rollback · `5-install` the inline `./sb install` operator path.

### 0 — happy paths (no wedge)

| Scenario | What it proves | Grounding |
|---|---|---|
| `0-happy-install` | A fresh hardened Ubuntu 26.04 guest installs the candidate via its real `install.sh`, tagged binary asset and published commit images. Binary version, newest `public.upgrade` row and health must match the candidate. | No wedge; `install-works` (STATBUS-359), release-ladder rung 4 |
| `0-happy-upgrade` | A normal unattended upgrade (v2026.05.2 → HEAD via the upgrade service) completes, data intact, with no watchdog or unexpected restart firing. | Supervised unit notify path (READY=1 / WATCHDOG=1) the inline scenarios miss; load-bearing: state=`completed`, NRestarts delta ≤ 2 |
| `0-no-egress` | On the installed candidate, all public egress is cut (REJECT, then DROP). Check for upgrades records 'cannot reach github.com' and the upgrader keeps running; a scheduled upgrade fails at once saying so; one `./sb install` exits 0 and supersedes a still-scheduled row; after egress returns, Check clears the error and a scheduled upgrade completes with its own log. Nothing starts unless scheduled. | ck1crs: discover off the watchdog's goroutine, discover error stamped, fail-fast claim, install supersedes; asserts `system_info`, row states/errors, NRestarts, `upgrade_state_log` |
| `0-install-over-v2026-09-0-schema` | A box installed at v2026.09.0 has `install.sh --version <candidate>` run over it; the install completes, the binary and database schema reach the candidate, and the box serves. No wedge: a real old-schema box is the input. | Pre-migration state probes must resolve on a schema that predates `rollback_finish_pending_at` / `state` (STATBUS-559); asserts the old schema first, then the candidate's binary, schema, upgrade row and health |

### 1-boot — pre-READY / startup

| Scenario | What it proves | Grounding |
|---|---|---|
| `1-boot-advisory-too-early` | The upgrade unit starts before the DB is accepting connections → systemd self-heals and the next start succeeds. | `Restart=always` + RestartForceExitStatus=42 (C16); NRestarts ≤ 2 |
| `1-boot-concurrent-install` | A second `./sb install` launched while one is mid-migration → it refuses with a clear "live upgrade in progress" diagnostic naming the holder PID, and inserts no second row. | Install probe-2 (live-upgrade) refusal (C10) |
| `1-boot-flag-stale-handoff` | An install that exits cleanly without releasing its in-progress flag → the upgrade service's stale-flag path converges (flag gone, services healthy). | R3 leak diagnostic; fix = release the flag on every exit |
| `1-boot-startup-timeout` | An upgrade that starts up slower than systemd's 120 s timeout → the unit IS killed (bounded restarts), and the operator's `./sb install` still recovers. | Static TimeoutStartSec contract, no activating-phase extender (C11); NRestarts ≤ 2 |

### 2-preswap — before the binary + migration swap

> The three pre-swap kill covers moved to the **upgrade-arc-harness** (real register+schedule path, no fabricated `./sb install` dispatch): `preswap-backup-kill-arc` (C3 — abort, never `completed`), `preswap-binary-swap-kill-arc` (C5 — recoverFromFlag HEAD-match), `preswap-checkout-kill-arc` (C4 — `restoreGitState` to the old commit). The legacy `2-preswap-{backup,binary-swap,checkout}-kill` scenarios (and the earlier `2-preswap-checkout-kill-legacy`) were retired once their arcs went [PROVEN]. (STATBUS-071 §9(5) 5d.)

### 3-postswap — after the swap (migrate / restart / resume)

> The post-swap kill covers moved to the **upgrade-arc-harness** arcs (real register+schedule path): `postswap-between-migrations-kill-arc` (C7 — killed between migrations → in-dispatch forward-recovery → `completed`), `postswap-mid-migration-kill-arc` (C6 — killed before the first pending migration → forward-recovery), `postswap-mid-tx-kill-arc` (cell b — killed mid-tx before commit → aborts, re-applies → `completed`; the safe-case control), `postswap-after-commit-kill-arc` + `after-commit-before-recorded-kill-arc` (cell c — killed right after V's transaction committed; since skvfnn V's db.migration row commits in that transaction, so the kill leaves V recorded, and with B's second migration still pending recovery restores the snapshot → `rolled_back`; before skvfnn this cell was the commit↔record gap, STATBUS-013/105), `postswap-container-restart-kill-arc` (C8 — `resumePostSwap` re-entry), `postswap-migration-timeout-arc` (C12 — watchdog keeps it alive → `completed`), `postswap-watchdog-reconnect-arc` (C15). The legacy `3-postswap-{between-migrations,mid-migration,mid-tx,container-restart,migration-timeout,watchdog-reconnect}-kill` scenarios were retired once their arcs went [PROVEN]. (STATBUS-071 §9(5) 5d.)

| Scenario | What it proves | Grounding |
|---|---|---|
| `3-postswap-migrate-killed-after-commit` *(RETIRED — superseded by the real register+schedule producers, STATBUS-071 P2)* | **RETIRED (file deleted; set-difference recorded on STATBUS-071).** The fabricated committed-but-unrecorded after-commit cell (STATBUS-017 rune-wedge fix regression guard) is now driven for real by TWO arcs covering its two distinct kill sites: `postswap-after-commit-kill-arc` (the daemon PARENT killed mid-stall — the boot-time `recoverFromFlag`/Resuming-latch recovery path) and `after-commit-before-recorded-kill-arc` (the migrate SUBPROCESS killed, parent survives — Layer 0 in-process `postSwapFailure` recovery, no boot required). Set-difference: `assert_upgrade_row_state`/`rolled_back`, `assert_flag_file_absent`, `assert_systemd_restart_counter_bounded`, `assert_health_passes`, and the orphan/ledger halves of `_assert_faithful_restore` all carry over (with bounds recalibrated to each arc's own real construction). The `UPGRADE_DIED_DURING_RESUME` error-match — specific to the boot-time Resuming-latch path the SUBPROCESS arc never takes — is carried instead by the sibling `postswap-container-restart-kill-arc` (asserts the same `ErrResumeDied` constant via its own parent-kill-then-restart construction). One sub-check named ILLUSORY and dropped: "synthetic migration file removed from disk" existed only because the fabrication itself committed a foreign git file mid-scenario; the real arcs' `V_VERSION` is a standing, already-committed working-lineage migration, so no analogous file-survival risk exists to check. | StallHere primitives; STATBUS-017 (cell c) |
| `3-postswap-resume-died-parked` *(RETIRED — superseded by `postswap-health-park-arc`)* | **RETIRED (STATBUS-071 dead-producer carve-out; file deleted).** The fabricated D-class park (a hand-built resume killed twice at the SAME boot-migrate step → death budget parks) was the interim net for the park SUBSTRATE — park state, alive-idle NRestarts bounded+frozen, siren-once, flag present, never-`rolled_back`, parked-skip across extra restarts, un-park to a clean terminal. That substrate is now proven on the REAL path (register+schedule, no fabrication) by `postswap-health-park-arc` — a B-class at-target health-past-warmup park — **green on wave 10 (CI run 29171998401)**, which is the "deleted when the rebuild goes green" condition of STATBUS-071 comment #12. The scenario's ONE unique residue — the **D-class same-step-twice park decision** (the `boot-migrate` same-step reason + `recovery_attempts=3` exhaustion) — has no on-cue real-path construction under STATBUS-145's minimal-boot-migrate geometry, so it stays covered at the LOGIC level by `cli/internal/upgrade/recovery_escalation_test.go` (`TestResumeEscalation_BootMigrateSameStepTwice`, `TestResumeEscalation_SameStepTwiceParksEarly`, `…_BudgetExhaustDataSafeRollsBack`). | Superseded per STATBUS-071 comment #12. Original grounding retained for history: STATBUS-046/D3 crash-resume death budget (`resumeEscalation`, same-step-twice) hoisted to `RecoveryBudgetGuard`; STATBUS-131 AC#3 (`UPGRADE_CALLBACK` survives `sb config generate`). |
| `3-postswap-rune-wedge` *(RETIRED — HISTORICAL, dead-producer class extinct; STATBUS-071 P5)* | **HISTORICAL (file deleted).** The rune shape's producer — the Apr-24 SDNOTIFY-collision-during-active-upgrade bug — is now DEAD: fixed by `e76505eec` (skips `--now` in the fixup during an active upgrade), `61e79e265` (lands the terminal UPDATE before the fixup), and `cb7344dd6` (adds the self-heal net). Under the King's dead-producer doctrine (comment #12) an extinct state is no longer a real operation to fabricate on cue; the LIVE code this scenario exercised (`resumeNewSb`'s containers-at-target self-heal) is now covered instead by the `postswap-converged-selfheal` arc (a REAL working-lineage upgrade converged, crashed at the converged-but-unlanded instant, self-healed to `completed` with `[completed-self-heal]` logged — first run in diagnosis; this retirement does not wait on it, per the architect's explicit sequencing). `fabricate_resume_state` reaches ZERO callers with this retirement and is DELETED — no sanctioned fabrication exceptions remain. | STATBUS-039 takeover + forward-when-at-target (historical); STATBUS-052 flock-confirmed quiesce (historical); STATBUS-044 AC#1 case 0 (historical); STATBUS-047 (the one-shot live rune recovery this scenario stood as the regression net for). Retired per STATBUS-071 comment #12 (dead-producer carve-out) and P5 (root-cause fixes cited above). |
| `3-postswap-worker-ddl-deadlock` | An upgrade whose migration needs a DDL lock the busy worker is holding → the installer must quiesce services first so the migration doesn't hang forever. | R1 quiesce-before-DDL (commit 02a144052); terminal within INSTALL_BUDGET_S |

> `3-postswap-migration-deterministic-error` was retired: an upgrade whose migration errors on every apply (cell e — genuinely unapplyable) is now covered by the **upgrade-arc-harness** failing arc (real V_fail → rollback → byte-identical clean-slate restore). (STATBUS-071 §9(5) 5d.)

> STATBUS-096's "eats all memory → OS kills it" coverage-map cell is exercised by the **upgrade-arc-harness** arc `postswap-migration-oom` (a real, running migration — `SELECT pg_sleep(60);` + a fixture table, bare, no fabrication — SIGKILLed via `docker compose kill` on its db container at a pg_stat_activity-confirmed midpoint, reproducing the OS OOM-killer's effect on Postgres deterministically; real memory pressure is forbidden as a trigger on the shared 4 GB harness VM, where the kernel's own OOM heuristics could take the daemon or sshd instead), **not** an install-recovery scenario: it needs the real register+schedule lineage the arc harness provides. Single-phase (no C/fixed phase) — terminal is `completed` (Run()'s own unconditional `EnsureDBUp` always revives the db before any recovery branch runs, so the killed migration always gets a live db back and completes forward on its re-attempt), fixture present, data intact. Best-effort legs: the STATBUS-017 boot-migrate fall-through line and STATBUS-109's db-unreachable backoff-retry marker (its first live firing in an arc), whichever path the run actually takes.
>
> STATBUS-095 piece 2's "runs past the ceiling → aborted" coverage-map cell is exercised by the **upgrade-arc-harness** arc `postswap-migration-ceiling` (a real, long-running migration — `SELECT pg_sleep(3600);`, bare — killed by OUR OWN internal `STATBUS_MIGRATE_UP_TIMEOUT` ceiling, armed via a systemd dropin + unit restart, contrast `postswap-migration-oom`'s external kill), **not** an install-recovery scenario. Unlike oom, nothing external ever revives anything here, so this IS a rollback story: terminal is `rolled_back`, V unrecorded, clean-slate fingerprint intact (the failing-arc apparatus applies verbatim), data intact. Asserts the named ceiling marker (`migration exceeded the ceiling (%s) — killed; rolling back`) and that the orphaned backend is reaped (the #14 leg).

### 4-rollback — during the built-in rollback

| Scenario | What it proves | Grounding |
|---|---|---|
| `4-rollback-abort-write-lands` *(RETIRED — superseded by the `restore-broke-reattempt` arc)* | **RETIRED (STATBUS-071 comments #16/#17; file deleted).** The git-corrupt ABORT terminal write (`state=failed` in ONE pass, ZERO kills, flag removed, STATBUS-136) is now proven for REAL by the **upgrade-arc-harness** arc `restore-broke-reattempt` (run 29344519124: a genuine dispatched upgrade + a real `killed-by-system-during-builtin-rollback` parent-kill + a real detached `pre-upgrade` branch deletion on the VM — environment manipulation of real machinery state, not a fabricated row). This scenario's OTHER half — the SAME box's flagless self-heal to `completed` — is NOT covered by the arc (the arc's corruption is real and permanent, so it never self-heals) and survives, narrowed + renamed, as `4-flagless-selfheal-at-target` below. | Superseded per STATBUS-071 comments #16/#17. Original grounding retained for history: STATBUS-136 `EnsureDBReachable`/`StartDatabaseRouteServingMayRun` before the terminal write on `d.rollback()`'s git-corrupt ABORT branch; killed the r17 x3 death loop. |
| `4-flagless-selfheal-at-target` *(RETIRED — superseded by `flagless-selfheal-at-target-arc`)* | **RETIRED (file deleted, commit 86c626ab0).** The STATBUS-039 flagless at-target self-heal is proven on the REAL path by the arc `flagless-selfheal-at-target-arc`: a real dispatched upgrade crashed at-target plus a real flag-file truncation produced the orphan `[at-target in_progress row + no flag]` entirely via real machinery; the real corrupt-flag reader removed the truncated flag (row untouched), and the same boot's `completeInProgressUpgrade` converged it to `completed` (`[completed-from-in-progress]`, `error=NULL`, data intact) — **[PROVEN]** run 29400318076, commit 074429076. That green run was this interim net's own advertised deletion condition. | Superseded per STATBUS-071 comment #17 (real-path successor); deletion commit 86c626ab0 records the arc header's illusory-health-assert note. |
| `4-rollback-abort-churn-then-alive-idle` *(RETIRED — superseded by `boot-migrate-churn-alive-idle-arc`, STATBUS-071 P4)* | **RETIRED (file deleted; set-difference recorded on STATBUS-071).** The flagless-churn-then-alive-idle property (STATBUS-144 AC#3: a post-terminal boot hits a floor-bound broken migration and, instead of restart-looping to `StartLimit` death, logs the diagnostic banner ONCE and stays alive-idle) is now driven for real by `boot-migrate-churn-alive-idle-arc`: a REAL failing-lineage dispatch crashed at the REAL mid-rollback instant (C9, exit 137); the flag was truncated by the real corrupt-flag reader (flagless) and a deterministically-failing ≤-floor migration was file-dropped (environment manipulation representing the shipped-broken-migration class, named in the arc's own header); the daemon's flagless boot-migrate hit it, exited 20, and the STATBUS-144 guard logged the banner once and stayed ALIVE-IDLE through a bounded watch window — NRestarts bounded+frozen, row correctly stayed `failed` (never self-healed, the box is genuinely behind), the broken migration never recorded, app/db/rest/worker serving throughout — **[PROVEN]** run 30369283526. Set-difference: banner-once, NRestarts-bounded, row-stays-failed, migration-never-recorded, and the serving asserts all carry over onto the real construction verbatim. | STATBUS-144 AC#3 (flagless post-terminal boot-migrate churn → alive-idle fix, shipped 46f979a3a); STATBUS-071 comments #16/#17 (dead-producer doctrine, interim-net framing, now superseded) — run 30369283526. |

> The STATBUS-031 rollback-restore watchdog cover (a large-DB `rollback()` restore that outruns `WatchdogSec`) is exercised by the **upgrade-arc-harness** arc `postswap-rollback-restore-watchdog` (V_fail → rollback → restore-stall at `exec.go` `inject.StallHere("restore-db-stall-watchdog")`), **not** an install-recovery scenario: this harness installs release images and re-tags them via `stage-head.sh`, so it can't build the per-commit V_fail image the real-upgrade trigger needs. The former `4-rollback-restore-watchdog` scenario (a death-during-resume trigger, now self-heal-blocked) was retired. (STATBUS-071 §9(5) 5c-hard.)

> STATBUS-134's 2-consecutive-rollback-deaths restore-broke terminal is exercised by the **upgrade-arc-harness** arc `rollback-pair-terminal` (deterministic PreSwap-wedge entry — the same C5→C9 lineage as the `rollback-kill-arc` that reshaped the retired `4-rollback-kill` scenario — with a SECOND, re-armed C9 kill added so the on-disk `(rollback, rollback)` step pair forms and `rollbackResumeIsTerminal` fires `state=failed` before any third restore attempt), **not** an install-recovery scenario: it needs the real register+schedule lineage `rollback-kill-arc.sh` already proved deterministic. Deliberately a SEPARATE arc from the (now-retired) `4-rollback-abort-write-lands`'s ABORT construction above — STATBUS-136's DB-start-before-write fix lives exclusively in the git-corrupt ABORT branch, structurally disjoint from this pair-terminal's (non-abort) kill site; one fabrication cannot exercise both (verified against shipped code, architect-ruled 2026-07-06).

> STATBUS-111's own arc-proof obligation (AC#1/#5, moved to STATBUS-071's coverage map at STATBUS-111's close) is exercised by the **upgrade-arc-harness** arc `restore-broke-reattempt`: the operator's `./sb install` re-attempt of a restore-broke row (`state='failed'` with a retained `backup_path`), driven on BOTH row shapes the STATBUS-111 probe can match — (i) the `rollback-pair-terminal` construction above, re-attempted to a real, byte-identical `rolled_back`; (ii) a REAL git-corrupt ABORT row (a real dispatch killed post-swap before its migration runs, then the pinned `pre-upgrade` branch is deleted for real on the VM — genuine machinery-state manipulation, not fabrication), whose re-attempt must REFUSE actionably (`ErrRollbackGitCorrupt`) before any destructive step. Also folds the former `4-rollback-abort-write-lands`'s own oracle (the ABORT terminal write lands in one pass) as a live proof rather than a fabrication — **[PROVEN] run 29344519124**. That scenario's ABORT half retired on this green run (the r19 pattern); its OTHER half (the flagless self-heal) was NOT provable by this arc and survives, narrowed + renamed, as `4-flagless-selfheal-at-target` (STATBUS-071 comments #16/#17 — the map's original single-deletion note was incomplete, corrected there).

### 5-install — the inline `./sb install` operator path

| Scenario | What it proves | Grounding |
|---|---|---|
| `5-install-bool-text-regression` | Re-run a healthy install with the worker active → the session-clean check doesn't misfire on a spurious bool→text cast. | Fix 11 (drop the `(...)::text` cast in `checkSessionsClean`) |
| `5-install-drifted-unit-reconciled` | Re-install on a *healthy* box whose systemd unit config has DRIFTED → the installer detects it (byte-compares the on-disk unit to the repo template) and rewrites + restarts the unit to re-arm the timers. | unit-reconcile fix; `checkServiceDone` byte-compare (a rewritten unit is inert until restart) |
| `5-install-seed-on-populated` *(DATA-LOSS GRADE)* | Re-install over a POPULATED DB → the installer classifies it as populated and **never** runs the destructive seed-restore. | R5 content classifier (commit 5dc66c237); load-bearing: `assert_demo_data_present` |
| `5-install-stage-a-killed-migrate` | Killed during a migrate subprocess (orphaned postgres backend) → re-run cleans up and completes, data intact. | Fix 3 Phase-1 cleanup + Fix 5b forward-recovery (Fix 1 prevents it in production) |
| `5-install-stage-b-pool-exhaustion` | Install while all DB connections are exhausted → install still proceeds (via the docker-exec bypass). | Fix 3 docker-exec when external connections fail |
| `5-install-stage-c-systemd-failed` | Install after the unit tripped systemd's start-limit (>10 starts / 600 s) → re-run resets the failed unit and proceeds. | Fix 4 `systemctl reset-failed` |
| `5-install-stage-d-advisory-zombie` | Install with a *dead* process still holding the migrate advisory lock → re-run detects the zombie (PID-liveness) and proceeds. | Fix 6 PID-liveness + empty-app-name catch-all |
| `5-install-stage-e-worker-busy` | Install while the worker is busy processing → install isn't fooled into a false "busy" failure. | Fix 8 (worker excluded from holders) / Fix 9 (no pool-busy false-fail) / Fix 10 (psql-only filter) |

`*(TBD)*` rows are scaffolded but not yet implemented. Full forensics + the complete C-class / R-tag priority map: `doc/archive/recovery-injection-scope-a-comprehensive.md` (2026-05 execution journal, archived — the CURRENT proof ledger is STATBUS-071's coverage map). Each `scenarios/<slug>.sh` header carries the complete per-scenario detail (inject site, expected behavior, status on current code).

## Coverage join table — every test names its diagram element

The upgrade diagrams (`doc/diagrams/upgrade-timeline.plantuml`, `upgrade-lifecycle.plantuml`,
`install-recovery.plantuml`) carry the diagram→test direction as in-diagram `TEST <slug>` /
`NO TEST (gap)` notes. This table is the reverse direction: every arc and scenario names the
diagram element it covers. Elements cite the sequence diagram's `== … ==` bands, the state
diagram's transitions, and the activity diagram's partitions/arms. The run-proof ledger
(which row is proven on which VM run) is STATBUS-071's coverage map.

### Arcs (`arcs/*.sh` — the real-dispatch family, STATBUS-071)

| Arc | Diagram element |
|---|---|
| `after-commit-before-recorded-kill-arc` | upgrade-timeline § new-sb-swapped → new-sb-upgrading — commit↔record cell (3), migrate-subprocess kill |
| `boot-migrate-churn-alive-idle-arc` | upgrade-timeline § Service boot — flagless deterministic boot-migrate → alive-idle (STATBUS-144) |
| `c-rollback-resurrection-arc` | upgrade-lifecycle § superseded — no resurrection through any door (STATBUS-160); upgrade-timeline § Complete / rollback |
| `claim-without-notify-arc` | upgrade-timeline § Schedule + dispatch — claim without a live NOTIFY (STATBUS-098) |
| `deploy-status-proof-arc` | upgrade-timeline § Schedule + dispatch — deploy pipeline RED-path status truth (STATBUS-170) |
| `failing-arc` | upgrade-timeline § commit↔record cell (e) — always-erroring migration → rolled_back, fix applies fresh |
| `flagless-selfheal-at-target-arc` | upgrade-timeline § Service boot — the flagless belt, at-target half (`[completed-from-in-progress]`) |
| `postswap-after-commit-kill-arc` | upgrade-timeline § commit↔record cell (3) — parent kill in the lost-stamp window |
| `postswap-between-migrations-kill-arc` | upgrade-timeline § commit↔record cell (4) — mid-delta, ledger advanced → rolled_back |
| `postswap-container-restart-kill-arc` | upgrade-timeline § new-sb-swapped resume tail — kill between app-services start and health |
| `postswap-converged-selfheal-arc` | upgrade-timeline § new-sb-swapped resume tail — converged-but-unlanded → `[completed-self-heal]` (STATBUS-192/193) |
| `postswap-health-park-arc` | upgrade-lifecycle § PARKED self-loop — park, siren-once, alive-idle, displacement (STATBUS-046/159) |
| `postswap-mid-migration-kill-arc` | upgrade-timeline § commit↔record cell (1) — pre-delta death → forward → completed |
| `postswap-mid-tx-kill-arc` | upgrade-timeline § commit↔record cell (2) — uncommitted pre-delta tx aborted → forward |
| `postswap-migration-ceiling-arc` | upgrade-timeline § delta under duress — MigrateUpTimeout ceiling kill → rolled_back |
| `postswap-migration-oom-arc` | upgrade-timeline § delta under duress — OS OOM-kills Postgres mid-delta → rolled_back |
| `postswap-migration-timeout-arc` | upgrade-timeline § delta under duress — slow-but-live delta survives the watchdog (STATBUS-012) |
| `postswap-rollback-restore-watchdog-arc` | upgrade-timeline § Complete / rollback — stalled restore, heartbeat keeps the box alive |
| `postswap-severed-proxy-refusal-arc` | install-recovery § Detect / crashed-upgrade — severed proxy → actionable named refusal (STATBUS-143) |
| `postswap-stopped-proxy-recovery-arc` | install-recovery § Detect / crashed-upgrade — stopped proxy → autonomous recovery (STATBUS-143) |
| `postswap-watchdog-reconnect-arc` | upgrade-timeline § new-sb-swapped resume tail — slow-but-advancing reconnect survives the watchdog |
| `preswap-backup-kill-arc` | upgrade-timeline § old-sb-upgrading — kill during the DB snapshot |
| `preswap-binary-swap-kill-arc` | upgrade-timeline § old-sb-upgrading — kill at the replaceBinaryOnDisk handover |
| `preswap-checkout-kill-arc` | upgrade-timeline § old-sb-upgrading — kill during git checkout |
| `restore-broke-reattempt-arc` | install-recovery § Detect / restore-reattemptable (STATBUS-111); upgrade-timeline § Complete / rollback — [HUMAN: restore-broke] |
| `rollback-kill-arc` | upgrade-timeline § Complete / rollback — kill mid-rollback() still converges |
| `rollback-pair-terminal-arc` | upgrade-timeline § Complete / rollback → upgrade-lifecycle § failed — exactly-2 rollback-death bound (STATBUS-134) |
| `transient-db-backoff-arc` | upgrade-lifecycle § 3 error classifier — backoff-retry resolves forward / exhausts to rollback (STATBUS-109/190) |
| `un-park-to-completion-arc` | upgrade-lifecycle § PARKED — both deliberate un-park exits (delta: rollback + re-trigger; no-delta: same-row completion) |
| `working-arc` | upgrade-lifecycle § completed — accept-the-fix re-stamp of a broken-but-succeeded migration (no re-run) |

### Scenarios (`scenarios/*.sh` — the install-ladder + boot battery)

| Scenario | Diagram element |
|---|---|
| `0-happy-install` | install-recovery § Detect / fresh-install + the full step-table (the no-injection baseline) |
| `0-happy-upgrade` | upgrade-timeline § the full happy path (claim → old-sb-upgrading → exit-42 → resume → completed) |
| `1-boot-advisory-too-early` | upgrade-timeline § Service boot — advisory lock before the DB is ready |
| `1-boot-concurrent-install` | install-recovery § Detect / live-upgrade → refuse |
| `1-boot-flag-stale-handoff` | install-recovery § Detect / crashed-upgrade — install-held stale flag |
| `1-boot-startup-timeout` | upgrade-timeline § Service boot — TimeoutStartSec stays bounded |
| `3-postswap-worker-ddl-deadlock` | install-recovery § step-table / [DDL] stop-app-services — quiesce before the DDL window |
| `5-install-bool-text-regression` | install-recovery § step-table / Database sessions — bool::text parse |
| `5-install-drifted-unit-reconciled` | install-recovery § step-table / Upgrade service — drift reconcile |
| `5-install-orphaned-db-volume-credentials` | install-recovery § Detect / fresh-db-incomplete → continue; step-table / Services — role passwords match .env.credentials; final check — API ready |
| `5-install-proxy-never-started` | install-recovery § step-table / Services — every service started and confirmed running |
| `5-install-seed-on-populated` | install-recovery § step-table / Seed gate (data-loss grade) |
| `5-install-stage-a-killed-migrate` | install-recovery § step-table / Database sessions — orphan backend cleanup |
| `5-install-stage-b-pool-exhaustion` | install-recovery § pre-detect cleanOrphanSessions — docker-exec bypass |
| `5-install-stage-c-systemd-failed` | install-recovery § step-table / Upgrade service — reset-failed |
| `5-install-stage-d-advisory-zombie` | install-recovery § step-table / Database sessions — dead-PID advisory lock |
| `5-install-stage-e-worker-busy` | install-recovery § step-table / Database sessions — holder filter, no false-fail |

Diagram elements with NO covering test say so in the diagrams themselves (`NO TEST (gap)`
notes): the pre-flight claim-window kill (STATBUS-197), the live-upgrade takeover arm,
`StateHalfConfigured`, `StateDBUnreachable`, the pre-1.0 legacy refusal, the inline
`StateScheduledUpgrade` dispatch, the `[HUMAN: unknown]` self-loop, and the operator
acknowledgement transitions (`skipped` / `dismissed`).

## Fix-to-scenario reverse mapping

When you regress a fix, here's what fails:

| Fix | Catches in scenario(s) |
|---|---|
| Fix 1 — sd_notify EXTEND_TIMEOUT | `5-install-stage-a-killed-migrate` (indirectly — without Fix 1 this scenario is more likely to recur) |
| Fix 2 — per-migration logging | All scenarios use `assert_step9_completed` (alias of `assert_step_database_sessions_completed`) which scans for `[N/M] Database sessions` lines by NAME (position/total wildcarded) |
| Fix 3 — cleanOrphanSessions docker-exec | `5-install-stage-a-killed-migrate`, `5-install-stage-b-pool-exhaustion`, `5-install-stage-d-advisory-zombie` |
| Fix 4 — systemctl reset-failed |
| Fix 5 — verifyUpgradeGroundTruth fail-loud + forward-recovery | `5-install-stage-a-killed-migrate` (forward-recovery completes the migration) |
| Fix 6 — application_name marker + Phase 2 advisory triage |
| Fix 7 — checkServicesDone docker compose ps positional | All scenarios (Fix 7's regression makes ALL installs short-circuit) |
| Fix 8 — checkSessionsClean exclude worker |
| Fix 9 — drop pool-saturation from checkSessionsClean |
| Fix 10 — application_name='psql' filter |
| Fix 11 — drop bool::text cast | `5-install-bool-text-regression` (and ALL scenarios — recheck-after-cleanup goes through this) |
| Services step — `checkServicesDone` requires every `all`-profile service running, db healthy and role passwords equal to .env; `runStartServices` starts them, syncs passwords (dbroles), restarts the password clients, and names any service not running | `5-install-proxy-never-started` (proxy/app/worker removed ⇒ step 8 RUNNING, not OK) + `5-install-orphaned-db-volume-credentials` phase c + Go `TestServicesNotRunning`, `TestRunStartServices*`, `internal/dbroles` |
| Final serving check — `verifyInstallServing` (every service running + rest admin `/ready` 200) before "Installation complete" | `5-install-orphaned-db-volume-credentials`, `5-install-proxy-never-started` + Go `TestVerifyInstallServing` |
| Final site check — `verifyAdvertisedSite` fetches each advertised origin as a user would (chosen name → 127.0.0.1, system-trust TLS when the certificate is ours); plain HTTP/supplied cert failures stop install, ACME failures print `HTTPS is not working yet: <reason>` (STATBUS-394 AC5) | `0-happy-install` (guest trusts the harness CA), `4-install-standalone-no-public-dns` (ACME warning line) + Go `TestProbeVisitClassifies_STATBUS394`, `TestVerifyAdvertisedSite_STATBUS394` |
| Fresh-db-incomplete detection — an install interrupted after the DB exists continues instead of the pre-1.0 refusal | `5-install-orphaned-db-volume-credentials` phase b + Go `TestDetectWith` (init-db-only / pre-1.0 / migrated) |
| Daemon role-password sync before first connect | `5-install-orphaned-db-volume-credentials` phase c (unit active) + Go `TestDaemonSyncsRolePasswordsBeforeFirstConnect` |
| unit-reconcile — `checkServiceDone` byte-compares the on-disk unit to the repo template; drift ⇒ rewrite + daemon-reload + restart | `5-install-drifted-unit-reconciled` (without it, a drifted unit on a healthy box is never rewritten — rune's stale 90/infinity persists) + the local Go guards `TestUnitFileMatchesRepo_*` (drift detection) + `TestRunInstallService_RestartsOnDriftToArmTimers` (re-arm) |

## Adding a new scenario

1. Create `scenarios/<phase>-<slug>.sh` — copy 0-happy-install.sh as a starting point.
   Phase prefix encodes WHEN in the upgrade timeline the wedge lands: `0-happy` (no wedge),
   `1-boot` (pre-READY / startup), `2-preswap` (before the binary+migration swap),
   `3-postswap` (after the swap, during migrate/restart/resume), `4-rollback`, `5-install`
   (the inline `./sb install` operator path). The slug is the canonical handle — the same
   string names the file, the runner, this table, the diagram TEST notes, and the code comments.
2. If you need a new wedge primitive, add it to `lib/wedge-helpers.sh` as a `simulate_*` function.
3. If you need a new assertion, add to `lib/assertions.sh` as `assert_*` returning 0 (pass) or 1 (fail).
4. Update this README's scenario catalogue — lead the new entry with its plain goal (die HERE → re-run ends THERE, data intact), mechanism as grounding — and add its row (test → diagram element) to the Coverage join table above. The same applies to a new arc.

## Probe conventions — PROBES OBSERVE, ASSERTS JUDGE; NO OBSERVATION WITHOUT A REASON (STATBUS-143)

A **probe** (a helper that reads VM state — a container state, a row column, a pid)
ALWAYS exits 0 and returns a *nameable* value. The **assert** — never the probe —
decides pass/fail, and it carries a **settle budget** wherever the expected state is
*eventual* rather than immediate.

The value a probe returns on failure MUST **name why it failed**. A bare `(unknown)`
is a dead end — it cost a full VM run (29212146524): a probe that demanded a running
proxy returned `(unknown)` on *every* poll for the whole settle budget, and the arc
log could not distinguish "the proxy genuinely isn't up" from "the probe's own remote
command is broken." The second turned out to be true and *deterministic*, not a
transient race — but the bare token hid that for an entire paid run. So:

- **`_probe` (lib/arc-helpers.sh) is the one channel for VM observation.** It runs a
  remote command, returns its stdout on success, and on ANY failure (transport OR
  command) returns `(unknown: <first stderr line, ≤120 chars, newline-stripped>)`. The
  reason is **bounded** and **single-line** because the value flows through `$(…)` and
  can reach a later `VM_EXEC` argument — a multi-line reason would re-open the quoting
  hazard class STATBUS-021 closed. The reason REPLACES any terminal `|| echo
  '(unknown)'`: a terminal echo swallows the remote command's non-zero exit and throws
  away the stderr that names it, fusing "state absent" with "probe broken."
- **State-demanding probes** (return a value the assert compares — a container state,
  a row column) call `_probe` and pass its value straight through. Under the arcs'
  `set -euo pipefail`, `_probe` never trips errexit inside `$(…)`; a failure surfaces
  as a named value one line before its own assertion, not an opaque `rc=1`.
- **Existence probes** ask a yes/no question, but keep the yes/no decision **local**
  (`svc=$(_probe "… ps -a --format '{{.Service}}'"); grep -qx proxy && echo yes || echo
  no`), so a broken remote command yields `(unknown: …)` instead of masquerading as a
  clean "no." Existence is immediate, so they still need no settle budget.
- **Probe the proven shape.** `proxy_state` reads running services with
  `docker compose ps --format '{{.Service}}'` — WITHOUT `-a`, so `ps` lists only running
  services by default, using ONLY the `.Service` template the severed sibling has always
  run GREEN. No new flag is introduced. The old two-field `--format '{{.Service}}
  {{.State}}'` form is what failed remotely; a probe reaches for the narrowest proven
  `docker compose` shape, not the richest one.
- **Settle budgets** (secondary, defense in depth): when the expected state arrives
  *after* the trigger (a container restart still finishing), poll the safe probe until
  it settles or a bounded budget expires, THEN assert. The wait establishes the
  precondition honestly — it does not weaken it: still running-or-refuse, just given the
  time the system genuinely needs. The reason-carrying probe, not the budget, is what
  diagnoses a *deterministic* failure — a budget only ever forgives a slow-but-real one.

The scar this codifies: `postswap-stopped-proxy-recovery-arc.sh` died `rc=1 at :140`,
then on re-run returned `(unknown)` for the FULL settle budget — proving the failure
was not a transient race but its own `proxy_state` probe: an `awk`-terminated
`--format '{{.Service}} {{.State}}'` pipeline whose remote `docker compose` invocation
failed deterministically, discarded behind `2>/dev/null || echo '(unknown)'`. Its GREEN
severed sibling survived the identical inject because its `proxy_present` probe used the
narrower `.Service`-only form. Both now route through `_probe`, so the next such failure
names itself in the arc log instead of costing a run to diagnose.

## Debugging a failing scenario

Fork a guest at the state the scenario starts from and drive its steps by hand (`ops/lxd-fleet/guest.sh`, above): that shows what happens at each step. To inspect the failed guest itself, re-run with `--keep-vm`: the failed fork `mr-<label>-<slug>` stays on the host after the run (no slot held; the sweep removes it after 4 h).

```bash
./dev.sh test-install-recovery --keep-vm 5-install-bool-text-regression
host=root@$(ops/lxd-fleet/up.sh)                                   # the fleet host
ssh -t $host lxc exec mr-<label>-5-install-bool-text-regression -- sudo -iu statbus
ssh $host lxc exec mr-<label>-5-install-bool-text-regression -- sudo -iu statbus ./statbus/sb psql -c "SELECT * FROM public.upgrade ORDER BY id DESC LIMIT 3;"
ssh $host lxc delete mr-<label>-5-install-bool-text-regression --force   # when done
```

For CI fault evidence, download the `lxd-fleet-comparison` artifact from the LXD child run (instructions below), which includes `comparison.tsv`, `fleet-status.txt` and per-scenario logs. Smoke and arc runs publish their own distinct artifacts.

## Cleanup

`cleanup_vm` deletes each fork on scenario exit unless `--keep-vm` (`KEEP_VM=1`). A run releases its marker and slots on exit; the host's sweep (`ops/lxd-fleet/fleet-sweep.sh`) removes markers and `s2-*`/`mr-*` forks older than 4 h that a killed run left, and `ops/lxd-fleet/reap.sh` deletes an idle host after 3 h. Hand-driven guests: `ops/lxd-fleet/guest.sh ls` and `guest.sh down <name>`.

## CI integration

The release fault gate is `.github/workflows/lxd-fleet.yaml`, dispatched by `release-fleet-orchestrator.yaml` after the dev canary. It ramps the named Ubuntu 26.04 `statbus-lxd-fleet` host on demand, builds candidate-pinned installed bases from pristine hardened guests using the real installer, and forks the required scenarios from checkpoints. Its `lxd-fleet-comparison` artifact holds `comparison.tsv`, per-scenario logs, and `fleet-status.txt`. The stable-release pre-flight requires a **successful whole LXD workflow at the RC commit** (`WorkflowLXDFleet`), not historical VM per-scenario marks. `SKIP_INSTALL_RECOVERY=1` is the retained operator bypass. A SUPERSEDED child is neutral to orchestration but cannot satisfy promotion. The former 40 GB disk scenario was dropped by owner decision on 2026-09-28 (STATBUS-417): LXD cannot present a real 40 GB filesystem without KVM, the 20/40 GB policy is unit-tested in `cli/internal/diskpolicy`, and smoke installs on real 40 GB VMs every candidate.

`test-smoke.yaml` and `upgrade-arc-harness.yaml` also run on the LXD host (M4). Each candidate-A arc forks smoke's `installed-<candidate>-standalone` with the demo dataset already loaded (the `-demo` layer below; missing or unproven fails loud, never a pristine reinstall); a historical base forks an exact-SHA checkpoint (`lxd_arc_a_ensure`); `LXD_ARC_A_REUSE=0` restores a fresh per-arc install and `LXD_ARC_DEMO_LAYER=0` a per-arc demo load, both for diagnosis only; host capacity is bounded by slots (`ops/lxd-fleet/admission.sh`), and `run-arcs.sh` and the workflow's `run-arc` job share `lxd/arc-job.sh`. `./dev.sh test-install-recovery` drives the same `lxd/run-smoke.sh` and `lxd/run-forks.sh` under its own `mr-*` namespace. Each candidate needs its per-commit images built by `images.yaml` before the LXD base build.

### Any commit pair: FROM -> TO (5y6670)

The ladder's paid rungs run from FROM to TO, each a release tag or a commit SHA, so a branch climbs smoke, the fault fleet and the arcs before any release exists. `lib/candidate-ref.sh` owns the ref: a tag keeps its name, a commit is labelled by its first 8 hex (its per-commit image tag and the version its `sb` reports), and that label stands in every LXD name, checkpoint provenance and the scenarios' `INSTALL_TARGET_TAG`. A commit TO installs through `install.sh --commit` (the same FRESH answers and certificate staging); a commit FROM is pinned as every baseline scenario's starting release (`HARNESS_FROM_REF`, read by both `release-baseline.sh` selectors); 0-happy-upgrade registers and schedules TO by SHA, so its row is release_status `commit`.

```bash
# Workflows: dispatch at TO (a branch whose tip is TO), name FROM.
gh workflow run test-smoke.yaml   --ref my-branch -f from=cd47eedcc
gh workflow run lxd-fleet.yaml    --ref my-branch -f from=cd47eedcc
gh workflow run upgrade-arc-harness.yaml --ref my-branch -f from=cd47eedcc -f scenarios=working
# Local drivers: same arguments.
test/install-recovery/lxd/run-smoke.sh --from cd47eedcc <to-sha> 0-happy-upgrade
test/install-recovery/lxd/run-forks.sh --from cd47eedcc <to-sha> --scenario 1-boot-startup-timeout
test/install-recovery/lxd/run-arcs.sh  --from cd47eedcc <to-sha> --arc working
# Manual runner (LXD, mr-* namespace): HEAD is TO; an untagged HEAD is a commit target.
./dev.sh test-install-recovery --from cd47eedcc 0-happy-install
```

An rc tag dispatched with no `from`/`to` is the release ladder's own run, unchanged. Everything else passes `lxd/ladder-candidate.sh` (workflows) or `candidate_ref_preflight` (drivers, manual runner) before any paid side effect, which refuses: a commit TO with no FROM, a FROM that is not an ancestor of TO, a ref with any of statbus-{sb,app,worker,db,proxy} missing at its 8-hex tag, and (workflows) a TO other than the dispatched commit, so the run's head_sha is the commit it proves. A commit run creates no tag or release and moves no canary or channel. Its bases are never pruned as superseded (release order does not apply); the reaper removes them with the box. TO must carry this harness (5y6670 or later), since the workflows run TO's scripts.

### Checkpoint tree (STATBUS-517)

Each state is built once per candidate and forked by every test that starts from it. `lxd_checkpoint_for_scenario` reads the choice from the scenario file itself.

The root is `hardened-nothing-installed` (STATBUS-556): the smoke ramp job builds it before both smoke jobs start, from a fresh `ubuntu:26.04` guest (the current point release) and the full `setup-ubuntu-lts.sh` an operator runs, every stage included, with no stage selection. Every `installed-*` base is a copy of its checkpoint plus that install; nothing else runs setup.

| Checkpoint | Built by | Forked by |
|---|---|---|
| `hardened-nothing-installed` | smoke ramp | Every installed base (copied), and install-time faults: the test of a failure during installation (`0-interactive-*`, `4-install-*`, `5-install-interrupted-*`, `5-install-database-route-interrupted`, `5-install-orphaned-db-volume-credentials`) |
| `installed-<candidate>-standalone` | smoke `0-happy-install` | Scenarios declaring `# LXD_START=installed-candidate`: they install cleanly first and then break something (`5-install-stage-a..e`, `5-install-bool-text-regression`, `5-install-proxy-never-started`, `5-install-live-upgrade-wait`, `6-uninstall-reinstall`). The fork answers their first candidate install (HEAD verified); later installs run for real |
| `installed-<candidate>-demo` | first arc to need it (`lxd_demo_ensure`) | Candidate-A upgrade arcs |
| `installed-<prev stable>-standalone` | fleet | Upgrade-from-previous-stable faults |
| `installed-<prev stable>-demo` | fleet (`lxd_demo_ensure`) | Previous-stable faults that call `populate_with_demo_data` (`0-https-only-egress`, `1-boot-concurrent-install`, `3-postswap-worker-ddl-deadlock`, `5-install-disk-threshold-repair`, `5-install-seed-on-populated`) |

A demo layer is its parent forked, `populate_with_demo_data` run once with the worker drained, then snapshotted. A test forking it runs `populate_with_demo_data` as before; the call confirms the drained worker instead of loading twice. Smoke's `0-happy-upgrade` still loads the dataset itself on every candidate, so the load path stays proven.

```bash
gh workflow run lxd-fleet.yaml --ref <candidate-tag>
gh run list --workflow lxd-fleet.yaml --limit 5
gh run download <run-id> --name lxd-fleet-comparison --dir tmp/lxd-evidence
```
# Harness failure-path self-test

Run `./dev.sh test-harness` before changing a scenario or harness library. It
starts an ephemeral sshd on localhost and proves that registered failure logs
reach the job output and local capture byte-for-byte before deletion, while
`KEEP_VM=1` captures without deleting. No scenario or library change may merge
unless every new failure branch is covered by this offline contract. A paid VM
run remains the final proof of real provider behavior, not the place to discover
missing harness diagnostics.
