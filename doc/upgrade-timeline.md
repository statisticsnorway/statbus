# Upgrade Timeline

The single authoritative reference for how StatBus upgrades itself: the end-to-end
timeline, the `public.upgrade` row lifecycle, the install ↔ service mutex, and the
fail-fast recovery contract.

> **First, the one rule for this whole area: [the only way to know if install and upgrade work is to run them](install-upgrade-testing.md).** This document is the *map* — it lets you think clearly through every case. The map is not the territory: a path is only proven by a real run (commit → push → CI image → run on a VM → observe → iterate), because the problem is too hard to reason out.

Three orchestration paths exist and must never fight each other. The mutex contract
described here is enforced in code so that running a manual install while the service
is mid-upgrade fails loud with a diagnostic, rather than corrupting state.

The recovery model is **fail-fast, one-shot**: an upgrade runs exactly once; on any
step failure or hang it rolls back to the pre-upgrade snapshot, records a terminal
state, and posts to Slack. There is no retry and no separate liveness sidecar — one
systemd unit owns the whole lifecycle.

## Serving artifact identity and release metadata

The generated definition is [public.release_identity(text)](db/function/public_release_identity(text).md).

This is public release **metadata**, not an observer of running processes. The caller
must first prove a full SHA independently. The app refreshes `/_statbus-build.json`
from the responding artifact with request and response `no-store`, then calls
`/rest/rpc/release_identity?p_commit_sha=<full SHA>`. Image publication stamps the
actual clean checkout SHA before compilation. Local builds are explicitly unknown.
Runtime environment/configured checkout does not change the static artifact.

Exact equality uses the existing unique upgrade SHA, regardless of lifecycle state
or history order. A missing/pruned row yields no metadata. Clients retain proven
artifact SHA but clear the label, reject ambiguous/malformed/mismatched responses,
and do not substitute recent history. Promotion can change release metadata without
changing the artifact SHA or registered build name.

The CLI supplies its positively resolved executable SHA and labels it as the invoked
program, not the separately serving app or the source of an install. The zero-argument
`running_identity()` remains a legacy history-derived query for released clients,
not updated clients' identity source. Security and public metadata access match that
legacy function. No singleton, identity writer or retention policy is introduced.

## Diagrams

**Test-coverage convention.** The diagrams double as a visual test-coverage map: every
failure-injection point carries a pale-yellow note `TEST <slug>: <the forward invariant the
test must prove>` — framed as the guarantee that must hold, not the failure. A point with no
covering test is marked `NO TEST (gap): <unproven invariant>`, so coverage holes are visible
at a glance. Slugs name `test/install-recovery/arcs/` (the `*-arc` real-dispatch family,
STATBUS-071) or `test/install-recovery/scenarios/` (the install-ladder + boot battery). The
join is two-way: the diagrams name their covering test here, and every arc and scenario names
its diagram element in
[test/install-recovery/README.md § Coverage join table](../test/install-recovery/README.md#coverage-join-table--every-test-names-its-diagram-element).
The run-proof ledger (which cell is proven on which VM run) is STATBUS-071's coverage map.

### Sequence — the upgrade timeline

The `== … ==` bands are the **citable named phases**. Code comments cite them as
`see upgrade-timeline.md § <band>`; keep the band labels, the `##` headers in
[The five phases](#the-five-phases), and the diagram source in sync.

<img src="diagrams/upgrade-timeline.svg" alt="StatBus Upgrade Timeline (sequence)" style="max-width:100%;">

Source: [`diagrams/upgrade-timeline.plantuml`](diagrams/upgrade-timeline.plantuml). The
`.githooks/pre-commit` hook regenerates the SVG whenever the `.plantuml` source is
staged — there is no manual freshness stamp.

### State — the `public.upgrade` row lifecycle

<img src="diagrams/upgrade-lifecycle.svg" alt="public.upgrade row lifecycle (state)" style="max-width:100%;">

Source: [`diagrams/upgrade-lifecycle.plantuml`](diagrams/upgrade-lifecycle.plantuml).

### Activity — the `./sb install` state ladder + recovery map

Where the sequence diagram above owns the upgrade *timeline*, this activity diagram owns the
`./sb install` path — the 9-state probe ladder, the dispatch, and the point at which each
install-internal failure is detected and recovered. Detailed in
[Install state ladder](#install-state-ladder).

<img src="diagrams/install-recovery.svg" alt="./sb install state ladder + recovery map (activity)" style="max-width:100%;">

Source: [`diagrams/install-recovery.plantuml`](diagrams/install-recovery.plantuml).

## The five phases

These match the `== … ==` bands in the sequence diagram one-to-one. The names are
stable so other code and docs can cite a precise section.

### Managing the upgrader

The long-running program is the **upgrader**, and `sb upgrader` is its command
group (`sb upgrade ...` holds the verbs that act ON upgrades):

| Command | What it does |
|---|---|
| `sb upgrader run` | The long-running process itself — what the unit starts. |
| `sb upgrader install` | Write + enable the systemd user unit (migrates a pre-rename `statbus-upgrade@` unit). The "Upgrader" step of `./sb install` is this same code. |
| `sb upgrader start` | Start the unit. |
| `sb upgrader stop` | Stop the unit under the upgrade lock; refuses while an upgrade holds it; returns only after the main process exited. |
| `sb upgrader status` | Read-only: unit state, the program its main process runs, and whether that is the `./sb` on disk. |

The unit was `statbus-upgrade@$USER.service` before STATBUS-527. The first
install or self-upgrade after the rename migrates a box: write + enable the
new unit, start it, then disable + delete the old one — under the upgrade
lock, so a stop never interrupts an upgrade. Old units' `ExecStart=sb upgrade
service` keeps working through a hidden alias until the follow-up removal.

### Service boot

systemd starts the single user unit `statbus-upgrader@$USER.service` (`Type=notify`).
The boot order is: **cheap, bounded init** (`EnsureDBUp` → connect → advisory lock →
`LISTEN`) → `sd_notify READY=1` → **boot `migrate up`** (the schema-skew guard,
service.go:1644) → `recoverFromFlag` (reconciling any flag left behind by a crashed
prior attempt — see [Recovery contract](#recovery-contract--fail-fast-one-shot)) →
the main loop. The DB-size-scaled work (boot `migrate up`, and any exit-42 resume)
therefore runs in the **active phase** under `WatchdogSec`, never in the
`TimeoutStartSec` window, so a large database can never blow the static start budget.
Because the watchdog is armed from `READY=1` and the main-loop idle heartbeat does not
exist yet, boot `migrate up` carries its **own always-ping `WATCHDOG=1` ticker** for
the subprocess duration, bounded by the shared 30-min `MigrateUpTimeout`
(STATBUS-012). The boot migrate is **floor-bounded** (STATBUS-145): it runs
`migrate up --to DaemonSchemaFloor` — only the daemon's own operating-floor
migrations, never an upgrade's delta. The delta applies **exactly once**, inside the
guarded resume pipeline (step 11 below), where the write-ahead stamp, the migration
ceiling, and the observed-state rollback all cover it; boot never applies it blindly.
The advisory lock guarantees a single live service per slot. On **failure** of the
boot `migrate up` guard: *with a service-held in-progress flag present*, the guard
**defers** to `recoverFromFlag` (the snapshot-restore owner) rather than refusing —
so a half-applied migration that can't be re-applied restores to `rolled_back`
instead of boot-looping (STATBUS-017). On a **flagless** boot whose floor migration
fails **deterministically** (exit 20 — the same SQL error on every attempt), the
daemon logs the loud `BOOT MIGRATE FAILED DETERMINISTICALLY` banner **once and stays
alive-idle** (STATBUS-144): re-running cannot help, the daemon's normal duties don't
need the pending schema, and the broken migration resurfaces actionably on the next
deliberate `./sb install` — never the pre-144 restart-loop into a silent StartLimit
death. It still refuses (terminal) for other no-flag / install-held failures — a
genuine stale-schema refusal with no recovery owner. Discovery's per-candidate image
verification feeds the watchdog per candidate (STATBUS-195), so a slow multi-candidate
pass is never mistaken for a hang.

### Schedule + dispatch

An operator or CI run schedules an upgrade: `./sb upgrade apply-latest` (or
`schedule <version>`) writes `public.upgrade` to `state='scheduled'` and fires a
`NOTIFY` on the upgrade channel. GitHub Actions `deploy-to-<slot>.yaml` workflows take
this path remotely; they never call `./sb install` directly. The listening service
wakes and **claims** the row atomically:
`UPDATE … WHERE state='scheduled' AND started_at IS NULL → in_progress`. If a racing
service or concurrent install wins first, the loser sees `RowsAffected = 0` and bails
with a clear diagnostic.

### Execute upgrade (pre-swap)

The pre-swap half of the pipeline, run on the old binary with the mutex held (the service
writes its own `Holder="service"` flag first — see [Flag-file mutex](#flag-file-mutex-install--service)).
The binary swap + `exit 42` is the **handover** (step 6): everything after it runs on the
**new** binary (see [Binary-swap restart + resume](#binary-swap-restart--resume)).

1. Pre-flight checks: downgrade guard, release-assets manifest, disk space, commit signature.
2. **writeUpgradeFlag** — `acquireFlock` opens the marker `O_CREATE|O_RDWR` and takes a
   non-blocking `flock(LOCK_EX|LOCK_NB)`; the mutex (the kernel lock on the held fd) is now held.
3. Maintenance mode on (the web UI shows "upgrading"); the **read-only upgrade window**
   engages (`ALTER DATABASE … SET default_transaction_read_only = on`, STATBUS-110) —
   external writes are blocked until completion or rollback, which is what makes any
   later rollback data-safe by construction. The pipeline's own sessions self-exempt
   on every (re)connect.
4. Stop application services; **take the DB snapshot** (recorded as `backup_path`).
5. `git checkout` the target commit.
6. **Binary swap (the handover)** — `replaceBinaryOnDisk` swaps `./sb`, the flag advances to
   `Phase=new-sb-swapped` (`PhaseNewSbSwapped`; pre-rename releases wrote `post_swap`,
   still read as a legacy alias), and the service `exit 42`s → systemd respawns it on
   the **new binary**.

**Fail-fast.** Any step (pre- or post-swap) from the snapshot (4) onward that errors *or
hangs* aborts the single attempt and routes to [Complete / rollback / park](#complete--rollback--park).
The attempt is never retried.

### Binary-swap restart + resume

Booting the new binary (the `exit 42` above) makes systemd restart the service **on the new
binary** — the unit declares `SuccessExitStatus=42` + `RestartForceExitStatus=42` — this is the
**one planned restart** of an upgrade. The fresh process **boots through the full
[Service boot](#service-boot) sequence**: cheap init → `READY=1` → **boot `migrate up`
to the daemon floor only** (STATBUS-145 — the upgrade's whole delta is still pending
here, deliberately: it applies inside the guarded step 11 below, never blindly at
boot) → the recovery step `recoverFromFlag`, which sees the on-disk marker say *the
new binary is booted* (`Phase=new-sb-swapped`) and continues the **same** attempt via
`resumeNewSb` → `applyNewSbUpgrading`. The remaining steps all run on the new binary:

7. `./sb config generate`.
8. `docker compose pull` the new images.
9. Start the database; wait for health.
10. Reconnect to the database.
11. `./sb migrate up --verbose` — **applies the upgrade's entire migration delta,
    exactly once and exactly here** (STATBUS-145): the write-ahead step stamp, the
    12-hour migration ceiling + orphan reap, the exit-20/22 classification, and the
    observed-state Behind → data-safe rollback all guard this one application site.
12. Start application services; wait for the **app health gate** (PostgREST `/ready`
    warm-up, then the functional probe). A health failure past warm-up is a
    deterministic B-class failure → **park at target** (see the park lifecycle under
    [Complete / rollback / park](#complete--rollback--park)): the park bounds a release
    that deterministically cannot serve and would otherwise loop through rollback and
    channel re-offer — never a completed lie, never a silent dark box.
13. **Serve-proven completion** (STATBUS-160/192 — `completed` means *this version
    verifiably serves*, at **every** writer): maintenance off → lift the **read-only
    window** (loud named-invariant escalation if the flip fails) → mark `completed_at`
    (`state=completed`) → **removeUpgradeFlag** (mutex released) →
    supersede older `available` rows; notify the UI; archive the snapshot. The same
    contract binds the flagless heal (`completeInProgressUpgrade`, STATBUS-192) and
    the containers-at-target self-heal (`resumeNewSb`, STATBUS-071) — no completed
    writer certifies a box that has not served through the health gate with the
    window lifted. This all runs **before** the fixup (rune-stuck-fix A): the
    terminal UPDATE must land on a live connection, and the fixup can restart
    docker/db and RST our pgx socket.
14. Post-upgrade install fixup (**last**): `runInstallFixup` runs `./sb install
    --non-interactive --post-upgrade-fixup` with `STATBUS_POST_UPGRADE_FIXUP=1`. By now
    the flag is **already gone** (step 13) and the upgrade is *complete*, not active. The
    signals make the child bypass the mutex (don't acquire, don't expect a flag) and skip
    state detection / row-authoring / log creation. `acquireOrBypass` recognizes the env
    signature and treats the absent flag as the **expected** steady state — no A17. (A
    bare hand-passed `--post-upgrade-fixup`, lacking the env signature, is audited as A17.)

The restart is expected exactly once. Any **other** restart while an upgrade is in progress
(a watchdog kill, out-of-memory, an operator `systemctl restart`) leaves the on-disk marker
in place. The box then decides **forward-or-roll-back from its real state on disk**: if the
binary and migrations are **already at (or past) the new version** (or the database is
unreachable), `recoverFromFlag` **finishes forward**; only when it can **confirm the box is
genuinely behind** (the binary or migrations didn't fully land, database reachable) does it
**roll back once** to this upgrade's own backup (STATBUS-039). A crash-resume **attempt
budget** bounds the forward regime (STATBUS-046): attempts are counted, a deterministic
failure at target parks on the **first** occurrence, and same-step-twice detection parks a
resume that dies at the same step twice — the rune loop-forever class cannot recur.

### Complete / rollback / park

- **Success — serve-proven:** the completed write happens only after the app health gate
  passed, maintenance is off, and the read-only window lifts (step 13 above). Then the
  flag is removed, older rows superseded, the UI notified, the Slack "OK" callback posted.
- **Confirmed-Behind failure → automatic rollback, always (one attempt, no retry):**
  the read-only window still holds. Non-exempt writes were refused, exempt writes are
  intentionally restored past, and a deliberate override forfeited its write by design,
  so restore is lossless by definition. This includes a bad migration; a missing or failed
  down migration is **N/A** because rollback restores the snapshot and never runs down
  migrations; and a stalled or aborted migration with partial changes. `rollback()`
  restores git state, the DB snapshot, and services, then records one of **three terminal
  tiers**:
  - `rolled_back` (`rolled_back_at` + `error`) — the snapshot restored cleanly; the
    server is **healthy at the old version**.
  - `failed` (`error`, no `rolled_back_at`) — the restore **also failed**; the server
    needs **hands-on recovery**.
  - `failed`, pre-restore ABORT (`error`, no `rolled_back_at`; code
    `ROLLBACK_FAILED_SERVICES_NOT_STOPPED`, label `failed-abort-services-live`,
    STATBUS-187) — before touching git or the database, `rollback()` stops
    `app`/`worker`/`rest`/`db` and positively re-checks (`compose.VerifyStopped`,
    allow-list `exited`/`created`/`dead`/absent, polled up to 30s) that every one is
    actually down — a `docker compose stop` that exits 0 is not proof, and rsyncing the
    database volume under a still-live postgres is a torn-restore data-corruption
    pathway. If any service is still up (running/restarting/paused/an unrecognized
    state) once the budget is exhausted, rollback ABORTS **before any restore step** —
    nothing has been touched yet, so there is nothing to unwind — same degraded/
    hands-on shape as above.

  The flag is removed and a Slack "FAILED" callback carries the exact failing step and
  reason. See [Recovery contract](#recovery-contract--fail-fast-one-shot).
- **Deterministic failure at-or-past target → PARK (STATBUS-046):** retry cannot change a
  failure that belongs to the release. Automatic rollback followed by channel re-offer
  would create an infinite upgrade-fail-rollback loop with nobody told — the Layer 2
  class the model exists to kill. The park is the bound: the row **stays `in_progress`**
  with `recovery_parked_at` + a named `recovery_parked_reason` and the error narrative
  (one atomic write, STATBUS-154/071), the flag stays on disk, the degraded-siren callback
  fires **exactly once**, and the unit sits **alive-idle**. Every automatic resume skips a
  parked row (STATBUS-135/193). A human dismisses the bad release or brings a fix through
  exactly two deliberate exits: a fix release whose claim atomically displaces the park
  to `superseded` (STATBUS-159), or `./sb install`, which un-parks for **one** fresh
  attempt. The anti-loop bound is the complete park rationale.
- **Position still unverifiable at the failure chokepoint after a crash → PARK:** the
  daemon cannot name the forward position. This is a direction hold, not a write-safety
  hedge: while the window is on rollback is lossless, and after the window is off the box
  is serve-proven and must complete. STATBUS-110's formal supersession in
  [`read-only-upgrade-window.md`](read-only-upgrade-window.md#effect-on-recovery--the-formal-supersession-statbus-110-ac3-2026-07-12)
  governs; do not re-derive it here.

## Upgrade-row lifecycle (the states)

`public.upgrade.state` is the `upgrade_state` enum; it is the authoritative lifecycle
record — code writes it explicitly on every transition. The
`chk_upgrade_state_attributes` CHECK constraint validates that the timestamp columns
match the declared state (illegal combinations are rejected at the DB layer), and two
partial-unique indexes (`upgrade_single_scheduled`, `upgrade_single_in_progress`) enforce
at most one row in each of those states. Authoritative column reference:
[`doc/db/table/public_upgrade.md`](db/table/public_upgrade.md).

| State | Meaning | Key timestamp invariant |
|---|---|---|
| `available` | Discovered by the service poll; not yet acted on. | all lifecycle timestamps NULL |
| `scheduled` | Queued for upgrade. | `scheduled_at` set, `started_at` NULL |
| `in_progress` | Claimed; the pipeline is running. | `started_at` set, `completed_at`/`rolled_back_at` NULL |
| `completed` | Upgrade landed. | `completed_at` set, `error` NULL |
| `rolled_back` | Forward failed → snapshot restored; healthy at old version. | `rolled_back_at` + `error` set |
| `failed` | Forward failed **and** restore also failed; needs hands-on. Also entered pre-restore if the stop-verification guard fails (`ROLLBACK_FAILED_SERVICES_NOT_STOPPED` / `failed-abort-services-live`, STATBUS-187). | `error` set, `completed_at`/`rolled_back_at` NULL |
| `skipped` | Operator chose not to apply an available upgrade. | `skipped_at` set |
| `superseded` | A newer release replaced this one before it ran. | `superseded_at` set |
| `dismissed` | Operator acknowledged a `failed`/`rolled_back` row. | `dismissed_at` set |

The spine the upgrade pipeline drives is `scheduled → in_progress → {completed |
rolled_back | failed}`; the other states are discovery/housekeeping (`available`,
`skipped`, `superseded`) and post-terminal operator acknowledgement (`dismissed`).

**The parked marker is orthogonal to `state`** (STATBUS-046): a parked row is
`state='in_progress'` **with `recovery_parked_at` set** — not a tenth state, but a
held position. It is a **deploy terminal** for anything reading convergence (the CI
deploy poll reports it red with the park reason, STATBUS-170) while remaining
non-terminal in the lifecycle: it resolves only through the two deliberate exits
named under [Complete / rollback / park](#complete--rollback--park). The
`upgrade_single_in_progress` unique index is exactly why a parked row must be
displaced (→ `superseded`) by a fix release's claim rather than left behind
(STATBUS-159).

### Two completed rows after a recovery (the two-row model)

Two *different* completion paths write `completed` rows, and a single `./sb install`
that heals a wedged box produces both — correctly:

- The **upgrade / recovery** path (`executeUpgrade` / `recoverFromFlag` →
  `applyNewSbUpgrading`) completes the *in-flight* upgrade row it was driving — logged
  `upgrade row [completed-normal]` (or `[completed-self-heal]` /
  `[completed-from-in-progress]`). All three writers are **serve-proven** (step 13
  above): none certifies a box that has not passed the health gate with maintenance
  off and the read-only window lifted.
- A **top-level `./sb install`** then records the *running* version as its own
  `completed` row via `completeInstallUpgradeRow` — logged `upgrade row
  [completed-install]`. On a recovery run this is the operator install's
  continuation after the heal finishes; on a plain install it is the normal
  nothing-scheduled path.

So a recovery that heals an older stuck upgrade and lands on a newer running version
legitimately leaves **two** completed rows (the healed one + the running one); the
labels distinguish them. The **post-upgrade fixup child** (`--post-upgrade-fixup`)
authors *no* row — it is a bypass-mode idempotent infra pass, not a row writer.

## Three orchestration paths

| Path | Entry point | Owns | Respects | When to use |
|---|---|---|---|---|
| **Upgrader** (automatic) | `./sb upgrader run` running as systemd user unit `statbus-upgrader@$USER.service` | End-to-end upgrade lifecycle: discover → schedule → execute → recover | Its own advisory lock, the shared **flock** mutex flag | Production norm. Discovers and applies releases on a poll cycle or on `NOTIFY`. |
| **Unified install** | `./sb install` | Single operator entrypoint — probes state and dispatches: fresh → step-table; scheduled row pending → `executeUpgrade` inline; crashed flag → recover + re-detect; live upgrade → refuse; pre-1.0 → refuse. | The shared **flock** mutex flag — step-table path acquires as `Holder="install"`, inline-upgrade path lets `executeUpgrade` write its own `Holder="service"` flag. | First-time install, repair, or dispatching a pending upgrade without waiting for the service tick. |
| **Cloud tool** | `./cloud.sh install <server>` | Fleet-level remote install: SSH + stop_and_unwedge + run `./sb install` + ensure_service_started | Its own fleet semantics; defers to the shared mutex for per-host safety | Operator updating a remote host from their own machine. |

GitHub Actions workflows (`deploy-to-<slot>.yaml`) trigger the **service** path — they run
`./sb upgrade apply-latest` remotely, which sends a `NOTIFY` the service picks up. Actions
never call `./sb install` directly.

## Install state ladder

`./sb install` runs `install.Detect` (`cli/internal/install/state.go`) once and dispatches
on the result. The 9 states are an ordered top-down ladder.

Unlike the upgrade *timeline* (a sequence), the install path is a **state classifier + an
idempotent step sequence** — its honest shape is an activity diagram. The diagram below shows
the probe ladder, the dispatch, and **where each install-internal failure is detected and
recovered** (the `partition` blocks are its citable phases, the analogue of the sequence
diagram's `==` bands):

<img src="diagrams/install-recovery.svg" alt="./sb install — state ladder + step-table (failure-handling map)" style="max-width:100%;">

Source: [`diagrams/install-recovery.plantuml`](diagrams/install-recovery.plantuml). Regenerated
by the same `.githooks/pre-commit` hook as the other diagrams.

The **Proven by** column closes the ladder↔test loop — slugs name
`test/install-recovery/scenarios/` or `test/install-recovery/arcs/` (`*-arc`).
A `—` marks a real, reachable state with **no dedicated test** (a coverage gap):

Before the ladder runs, a box with `.env.config` and `.env.credentials` but no
generated `.env` gets `.env` regenerated by the Settings step, under the install
mutex claimed fresh-only (a live or stale marker means no restore; Detect then
classifies the marker): the database probe reads its route from `.env`. Detect
then classifies the box from the real database. A settings error refuses there
(exit 78) before the database or services are touched; generated files and
missing credentials may already be written. An invalid custom certificate is
shown to the operator as its classified cause and fix. On a running box the
later "Apply config changes" step recreates every service, because the snapshot
it diffs against is the restored file.

| # | State | Probe signal | Dispatch | Proven by |
|---|---|---|---|---|
| 1 | `StateFresh` | no `.env.config` | step-table (set up a clean install) | `0-happy-install` |
| 2 | `StateLiveUpgrade` | flag present, flock held | crash-looping unit (`NRestarts ≥ 3`) → SIGKILL-class takeover, treat as state 3 (STATBUS-039); genuinely progressing → refuse with diagnostic — point at `journalctl` | `1-boot-concurrent-install` (refuse arm; the takeover arm is a gap) |
| 3 | `StateCrashedUpgrade` | flag present, holder PID dead | `RecoverFromFlag` → re-`Detect` → re-dispatch | `1-boot-flag-stale-handoff` (install-held stale flag); every kill-family arc's recovery dispatch (e.g. `preswap-backup-kill-arc`); `postswap-stopped-proxy-recovery-arc` / `postswap-severed-proxy-refusal-arc` (STATBUS-143 probe-route + refusal) |
| 4 | `StateHalfConfigured` | `.env.config` present, `.env.credentials` missing | step-table | — (gap) |
| 5 | `StateDBUnreachable` | creds present, DB not reachable | step-table (brings services up) | — (gap) |
| 6 | `StateLegacyNoUpgradeTable` | DB up, no `public.upgrade` table | refuse — pre-1.0 install, manual path in `doc/CLOUD.md` | — (gap) |
| 7 | `StateScheduledUpgrade` | pending row (`state='scheduled'`, `started_at IS NULL`) | `executeUpgrade` inline via `upgrade.Service.ExecuteUpgradeInline` | — (gap on the inline path; service path: `0-happy-upgrade`, `claim-without-notify-arc`) |
| 8 | `StateRestoreReattemptable` | `failed` row with retained `backup_path` | replay the restore — human-gated via `./sb install`, never the auto service (STATBUS-111) | `restore-broke-reattempt-arc` (both classes: replay → honest `rolled_back`; still-corrupt git → actionable refusal) |
| 9 | `StateNothingScheduled` | no pending row; everything else healthy | step-table (idempotent config-refresh checkpoint) | `5-install-drifted-unit-reconciled` |

The install-internal failures are recovered inside the **step-table** (and the pre-detect cleanup),
not at a ladder state. Their scenario coverage (closing the rest of the loop):

| Recovery point (`cli/cmd/install.go`) | Failure handled | Proven by |
|---|---|---|
| pre-detect `cleanOrphanSessions` (:293) | pool exhausted; docker-exec peer-auth bypass | `5-install-stage-b-pool-exhaustion` |
| `Database sessions` step (:561) | orphan psql backend from a killed migrate subprocess | `5-install-stage-a-killed-migrate` |
| `Database sessions` step (:561) | dead-PID zombie holding the migrate_up advisory lock, empty `application_name` (rune PID 9962) | `5-install-stage-d-advisory-zombie` |
| `Database sessions` step (:561) | live worker legitimately holding advisory locks — no false-fail | `5-install-stage-e-worker-busy` |
| `Database sessions` step (:561) | `checkSessionsClean` bool::text parse (`'t'` vs `'true'`) | `5-install-bool-text-regression` |
| `[DDL] QuiesceClients` (:614) | worker `AccessShareLock` vs migration `AccessExclusiveLock` — bounded, no hang | `3-postswap-worker-ddl-deadlock` |
| `Seed` gate (:562) | populated DB must route to migrate-forward, never destructive seed-restore | `5-install-seed-on-populated` (data-loss grade) |
| `Upgrader` step (:567) | unit in `failed` state (StartLimit trip) → `reset-failed` + enable + start | `5-install-stage-c-systemd-failed` |
| `Upgrader` step (:567) | drifted on-disk unit on a healthy box → rewrite from template | `5-install-drifted-unit-reconciled` |

The inline dispatch for state 7 claims the scheduled row atomically (`UPDATE … WHERE
state='scheduled' AND started_at IS NULL`) — a racing service or concurrent install that
wins first leaves the loser with `RowsAffected = 0`, which bails cleanly. After a
successful inline upgrade, if the systemd upgrade unit is active, install restarts it so
the long-running service picks up the new binary and migrations.

## Fresh-install seed restore

A genuinely fresh box does not replay every migration from zero. It restores a
pre-migrated `pg_dump` **seed**, then applies only the migrations newer than the seed.
The seed is created as a developer/CI activity and shipped as the commit-tagged image
`ghcr.io/statisticsnorway/statbus-seed:<commit_short>`; the full creation lifecycle and
the `seed.json` field schema live in
[`doc/DEVELOPMENT.md` § Database seed](DEVELOPMENT.md#database-seed).

The restore is the **Seed step** of the `./sb install` step-table
(`cli/cmd/install.go:562`) — the same step-table every install path runs (fresh → state 1,
idempotent refresh → state 8, and the post-swap install fixup the upgrader runs
**under systemd**, step 13 of [Execute upgrade](#binary-swap-restart--resume)). Runtime
order on a fresh box:

1. **Gate** — `checkSeedRestored` (`cli/cmd/install.go:1412`) runs the Seed step **only**
   against a genuinely fresh DB: no user data **and** no applied migrations. `seedFreshness`
   reads this directly (which tables exist, then whether any holds a row); a populated DB
   skips the step, and a database that cannot be read stops the install, so a seed restore
   can never overwrite real data. This same gate is what makes the step a safe no-op when the
   systemd upgrader runs the install fixup against an already-populated DB.
2. **Fetch** — `./sb db seed fetch` resolves `commit_short` (from `.env`'s `COMMIT_SHORT`,
   else `git rev-parse --short=8`) and pulls `statbus-seed:<commit_short>`, extracting
   `/seed.pg_dump` + `/seed.json` with `docker create` + `docker cp` — the image is never
   run (`cli/cmd/seed.go:159`).
3. **Restore** — `./sb db seed restore` runs `pg_restore --clean --if-exists --no-owner
   --disable-triggers --single-transaction` (`cli/cmd/seed.go:237`). `--single-transaction`
   makes it all-or-nothing — there is no "warnings but data restored" outcome — and
   `runPgRestoreAtomic` fails the install loudly if a future change ever drops the flag
   (`cli/cmd/seed.go:246`). The restore brings in the `db.migration` rows recorded at
   seed-creation time (the `migration_version` in `seed.json`).
4. **Migrate the delta** — the **Migrations step** (`cli/cmd/install.go:563`) runs
   `migrate up`, which reads the just-restored `db.migration` via `listAppliedVersions`
   (`cli/internal/migrate/migrate.go:487`) and applies only versions newer than the seed
   (`cli/internal/migrate/migrate.go:740`), then re-runs `post_restore.sql`
   (`cli/internal/migrate/migrate.go:912`).
5. **Normal service** — the remaining install steps (JWT, users, signers, upgrader)
   run, and the box enters its normal lifecycle at [Service boot](#service-boot).

The Seed step is non-fatal: if no image is published for the commit, or the daemon is down,
`runSeedRestore` falls through (`cli/cmd/install.go:1495`) and the Migrations step replays
every migration from zero — slower, identical end state.

## Flag-file mutex (install ↔ service)

### What the mutex protects against

The upgrader and `./sb install` both mutate the same things — the `./sb` binary
file, the git working tree in `~/statbus/`, the `public.upgrade` table, and the DB schema
via migrations. Running both concurrently would interleave these mutations unpredictably.
The mutex ensures at most one orchestrated actor mutates state at a time.

### The primitive: `~/statbus/tmp/upgrade-in-progress.json` + a kernel flock

Both the service (`writeUpgradeFlag`) and `./sb install` (`AcquireInstallFlag`) acquire the
marker through the same `acquireFlock` (`cli/internal/upgrade/service.go`): open
`O_CREATE|O_RDWR`, take a non-blocking **`flock(LOCK_EX|LOCK_NB)`** on the open fd, then
truncate and write the holder's metadata. The mutex is the **kernel advisory lock on the
fd**, not the file's existence.

This makes stale locks impossible: the holder keeps the fd open for the full duration, and
on any exit — graceful, crash, or `SIGKILL` — the kernel closes the fd and **auto-releases
the lock**. The file *content* persists on disk (it lives outside the DB volume, so a
rollback doesn't erase it) only so the next acquirer can read the prior holder's metadata,
reconcile, then truncate and write its own. File presence therefore means "a holder is live
(flock held) **or** a holder crashed leaving content to reconcile (flock free)"; liveness is
decided by **trying the flock**, never by the file existing. The `Holder` field records
which actor owns it.

On contention the second `flock(LOCK_EX|LOCK_NB)` returns **`EWOULDBLOCK`** immediately — it
does not block and does not deadlock. The caller reads the on-disk metadata to name the live
holder in a diagnostic. `PID`/`pidAlive(PID)` are **diagnostic only** (which message to
print), not the liveness source of truth.

### Flag schema (`UpgradeFlag` in `cli/internal/upgrade/service.go`)

```go
type UpgradeFlag struct {
    ID          int       `json:"id"`           // public.upgrade.id (0 when Holder=="install")
    CommitSHA   string    `json:"commit_sha"`   // target commit ("" when Holder=="install")
    CommitTags  []string  `json:"commit_tags,omitempty"` // release tags at CommitSHA; empty for install-held or untagged
    PID         int       `json:"pid"`          // os.Getpid() at write
    StartedAt   time.Time `json:"started_at"`
    InvokedBy   string    `json:"invoked_by"`   // e.g. "scheduled", "operator:jhf"
    Trigger     string    `json:"trigger"`      // coarse bucket for logs
    Holder      string    `json:"holder"`       // "service" or "install"
    Phase       string    `json:"phase,omitempty"`       // "" PreSwap | "post_swap" | "resuming" — the recovery discriminator
    Recreate    bool      `json:"recreate,omitempty"`    // replay --recreate on resume
    BackupPath  string    `json:"backup_path,omitempty"` // finalized snapshot dir; restored by the Resuming rollback
}
```

The `Phase` field is the monotonic recovery ladder (PreSwap → PostSwap → Resuming), each
rung consumed exactly once — see [Recovery contract](#recovery-contract--fail-fast-one-shot).

### Holders and ownership handoff

Two holders, distinguished by the `Holder` field:

- `Holder="install"` — written by `acquireOrBypass` when install runs the step-table.
  Released by `defer ReleaseInstallFlag` on any exit. `ID=0`, `CommitSHA=""` (install
  writes no `public.upgrade` row).
- `Holder="service"` — written by `writeUpgradeFlag` inside `executeUpgrade`, regardless
  of who invoked it.

When `./sb install` routes to the **scheduled-upgrade** dispatch (state 7), it does **not**
acquire the install-held flag. `executeUpgrade` writes its own service-held flag internally
before any destructive step. Ownership of the mutex transfers cleanly across the boundary
via this filesystem-level handshake. **Do not** wrap `svc.ExecuteUpgradeInline` with an
install-flag acquire — the install already holds the flock, so `executeUpgrade`'s own
`acquireFlock` would fail with `EWOULDBLOCK` (a second exclusive flock via a new fd on a
file the process already locks is denied). Let `executeUpgrade` write its own
`Holder="service"` flag instead. The step-table path and the inline-dispatch path are
mutually exclusive within a single `./sb install` run: either `acquireOrBypass` runs
(step-table) or it does not (inline).

### Decision tree at `./sb install` entry

`./sb install` first runs `install.Detect` (the ladder above). Dispatch then branches:

- **StateLiveUpgrade** (flag present, flock held) → two arms (STATBUS-039):
  a **crash-looping** unit (`NRestarts ≥ 3` — a healthy upgrade restarts once by design,
  the exit-42 handoff) is **taken over**: reclassified as crashed-upgrade and quiesced
  SIGKILL-class (`mask --runtime` → `kill -s SIGKILL` → verify dead → `stop` → `unmask`;
  never SIGTERM — an in-flight upgrade answers TERM with a rollback). A
  **genuinely-progressing** upgrade (low restart count, or any probe failure —
  conservative) keeps the refusal: wait, or watch
  `journalctl --user -u 'statbus-upgrader@*' -f`.
- **StateCrashedUpgrade** (flag present, PID dead) → call `RecoverFromFlag` directly (no
  install-flag acquire), then re-`Detect` and re-dispatch. Recovery reads `Holder`:
  `"service"` reconciles the `public.upgrade` row, `"install"` just removes the file.
- **StateScheduledUpgrade** (pending row) → delegate to `upgrade.Service.ExecuteUpgradeInline`.
  Install does **not** acquire the flag itself; `executeUpgrade` writes its own
  `Holder="service"` flag internally.
- **All other states** (Fresh, HalfConfigured, DBUnreachable, NothingScheduled) → run
  `acquireOrBypass`, then the step-table:

```
Bypass signal set (--post-upgrade-fixup or STATBUS_POST_UPGRADE_FIXUP=1)?
│
├── Yes → Verify-only; proceed without acquiring (the post-completion fixup):
│         • flag present → "bypass honored, PID X, holder=Y, invoked_by=Z"
│         • flag absent + env signature → EXPECTED: the upgrade already completed
│           and removed its flag (rune-stuck-fix A). Proceed quietly, no invariant.
│         • flag absent + no env signature → A17 (genuine misuse: a bare
│           --post-upgrade-fixup hand-passed with no upgrade in flight).
│
└── No → AcquireInstallFlag (via acquireFlock — O_CREATE|O_RDWR + flock(LOCK_EX|LOCK_NB)).
        │
        ├── Success → Proceed; defer ReleaseInstallFlag (removes the file
        │             iff our PID still owns it as Holder="install").
        │
        └── EWOULDBLOCK (flock held by a live holder) → Read the existing flag for diagnostics:
            │
            ├── Live PID, Holder=="service" → "Upgrade in progress: PID X
            │       is running. Wait for it to complete:
            │         journalctl --user -u 'statbus-upgrader@*' -f"
            │
            ├── Live PID, Holder=="install" → "Another ./sb install is
            │       already running: PID X. Wait for it to complete."
            │
            └── Dead PID (any holder) → unreachable from acquireOrBypass.
                    install.Detect returns StateCrashedUpgrade first;
                    RecoverFromFlag reconciles the flag before dispatch.
```

Key invariant: exactly one actor ever holds the flag.

### Cleanup paths (all must remove the flag)

| Path | Location |
|---|---|
| Normal completion | `executeUpgrade` end, `service.go` |
| Rollback on failure | end of `rollback()`, `service.go` |
| Direct failure (e.g., `pullImages`) | end of `failUpgrade()`, `service.go` |
| Self-update restart recovery | `recoverFromFlag`, `service.go` |
| Crash recovery | `recoverFromFlag`, `service.go` |
| `completeInProgressUpgrade` | `service.go` |
| Install-holder release | `ReleaseInstallFlag`, `service.go` (deferred from `runInstall`) |

If any new code path writes the flag, it MUST also remove it on all exit paths.

### Bypass signals — use with care

Two signals exist; either triggers the bypass: the CLI flag `--post-upgrade-fixup`
(hidden from `--help`) and the env var `STATBUS_POST_UPGRADE_FIXUP=1`. **Only one caller
sets these: `runInstallFixup` in `cli/internal/upgrade/exec.go`**, called at the **tail**
of `applyNewSbUpgrading` — *after* the terminal `completed` UPDATE and `removeUpgradeFlag`
(rune-stuck-fix A). So by the time the fixup runs the flag is already gone; the signals
are **load-bearing**, not just audit: they make the child bypass the mutex (don't acquire,
don't expect a flag) **and** skip state detection, row-authoring, and install-log creation
(without which it would author a second `completed` row for the running version). The env
var is also the signature `acquireOrBypass` uses to tell the EXPECTED flag-absent fixup
from a genuine hand-passed-flag misuse (the latter audited as A17). Operators must never
set either; an operator who thinks they need to bypass the mutex is almost certainly
facing a stale flag from a crash and should follow the abort message.

### Legacy flag files

Flag files written before Release 1 lack `PID`/`StartedAt`; unmarshal gives `PID=0`, and
`pidAlive(0)` returns false by design (the `pid <= 0` guard), so legacy flags are correctly
diagnosed as "crashed — recovery required". Flag files written before Release 1.1 lack
`Holder`; the empty default is treated as `"service"` everywhere it matters.

## Recovery contract — fail-fast, one-shot

There is exactly **one** recovery algorithm in production: **try forward once; on any step
failure or hang, restore from the pre-upgrade snapshot and record a terminal state.** No
mode parameter, no operator-facing `--recovery` flag, no retry loop, and no separate
liveness sidecar — a single systemd unit owns the lifecycle.

### Forward vs rollback — in plain terms

An upgrade has exactly **one point of no return: the moment the box boots the new binary**
(in the code, the flag's `Phase` flips `PreSwap` → `PostSwap` at the binary swap). Everything
before it — downloading the new code, maintenance mode, taking the database backup — is
reversible preparation. Booting the new binary is the commit: from there the box runs the new
version and applies its migrations.

If the box crashes mid-upgrade and restarts, recovery picks one of two directions:

- **Roll back** — undo: restore the database backup, return to the **old** version. Ends old
  and healthy.
- **Go forward** — finish the remaining steps, end on the **new** version.

The rule is **go forward whenever it is still possible; roll back only when the box is
*confirmed* stuck behind**. Recovery decides from what is actually on disk (the binary, and
which migrations ran):

1. **Crashed before booting the new binary** → nothing was committed and the database is
   untouched (no migrations have run yet) → **roll back** trivially: there is nothing to undo,
   just restart on the old binary.
2. **Crashed after booting the new binary** → committed to new; check whether it is actually
   *at* the new version:
   - **Already at the new version** (everything landed, perhaps only bookkeeping left) →
     **finish forward**. Never roll back here — the box may already have served the new
     version and accepted data the backup predates. It keeps trying forward, loudly, until it
     completes.
   - **Confirmed behind** (a binary or migration did not fully land, and we can prove it) →
     **roll back once** to this upgrade's own backup → old.
   - **Cannot tell** (database unreachable mid-check) → **go forward** — never destroy data on
     a guess; re-check on the next restart.

The case this is built for is the **torn window**: the box is killed in the instant between a
migration committing and being recorded. The observed state reads *behind* (the record never
landed), so going forward fails on "relation already exists" → **roll back to old** → the
operator retries. The box never ends half-upgraded: it ends either fully new (forward
finished) or fully old (rolled back), chosen deliberately from the observed state — never by
accident. The mechanism that enforces this is `recoverFromFlag`, below.

### `recoverFromFlag` (startup state reconciliation)

Called once at service startup before the main loop, and by `./sb install`'s
crashed-upgrade dispatch (state 3). It reconciles any flag on disk:

1. **No flag** → Idle; proceed.
2. **Flag present, owning PID alive and not us** → pathological (the advisory lock should
   prevent two services; an install holder would be a surprise concurrent operator). Log
   an error, refuse to clean up, leave the flag for the operator.
3. **Flag present, PID dead, `Holder="install"`** → install crashed; there is no
   `public.upgrade` row to reconcile. Remove the flag.
4. **Flag present, PID dead, `Holder="service"`** (or empty legacy) → the service died
   mid-upgrade. The discriminator is the flag's **`Phase`** field — a monotonic ladder —
   **with the observed state deciding direction before anything destructive** (STATBUS-039, the
   transactional model: *forward when logically possible; a died attempt is not
   impossibility*):
   - **`Phase=PreSwap`** (`""` — the default, written before `replaceBinaryOnDisk`) → the
     attempt died **before** the binary-swap commit boundary. The DB volume is unchanged (the
     pre-upgrade backup is an rsync *out*), and the restore is a no-op **by identity**: a
     PreSwap flag carries an empty `BackupPath` (it is stamped only at the PostSwap
     transition, after the snapshot's atomic commit-rename), and the identity-keyed
     `restoreDatabase` refuses to touch the volume when no snapshot was recorded. **Roll
     back** — mark the row terminal, restart services on the unchanged binary. Never
     self-heal: a `PreSwap` flag says nothing about whether the commit boundary was reached.
   - **`Phase=new-sb-swapped`** (stamped after `replaceBinaryOnDisk`, before the exit-42
     handoff; pre-rename releases wrote `post_swap`/`resuming`, read as legacy aliases) →
     the planned restart landed on the new binary. **Resume** (`resumeNewSb` →
     `applyNewSbUpgrading`: config gen → pull → db up → health → reconnect → migrate →
     app up → health → serve-proven complete). This is the legitimate continue. A
     **parked** row is skipped here entirely — alive-idle, flag kept, no attempt
     consumed (STATBUS-046/135).
   - **The resume died again** (watchdog SIGABRT on a hung step, OOM, reboot, kill —
     detected by the flag's persisted `Step`/`PriorDeathStep`, not a phase): **the
     observed state decides** via the tri-state ground-truth check (binary
     at-or-descendant of the target + migrations at-or-past the on-disk max):
       - **Behind** (`cannot-reach-new`, confirmed: binary mismatch, or migrations missing
         with a reachable DB) → **one-shot rollback, always**, to *this upgrade's own*
         snapshot (`flag.BackupPath`, identity-keyed). The window still holds every
         client, nothing new exists, and restore is provably data-safe even for bad,
         stalled, aborted, or partially applied migrations; down migrations are never
         involved. Mark the row terminal (`rolled_back`, or `failed` if the restore also
         fails). Backward exists to regain a runnable state to go forward from when the
         fix ships.
       - **AtTarget** (`already-at-new`) → resume **forward** again, under the
         **crash-resume attempt budget** (STATBUS-046). Each retry is loud and
         heartbeated, but never unbounded: a **deterministic** failure parks on its
         **first** occurrence, a resume dying at the **same step twice** parks, and
         **budget exhaustion** parks. The reason is the anti-loop bound: a
         release that deterministically cannot serve would otherwise be restored,
         re-offered by its channel, and fail forever with nobody told. The parked box
         instead sits alive-idle with its named reason and one siren.
       - **Unknown** (`position-unreadable`, DB unreachable mid-check) → follow
         STATBUS-110's formal supersession in `doc/read-only-upgrade-window.md`; the
         window makes rollback lossless while it is on, and once it is off the box is
         serve-proven and must complete. Resume forward; the next pass re-checks. If
         position remains unverifiable at the persistent-failure chokepoint, PARK because
         direction cannot be named, not to preserve a write.
   - **Any other `Phase` value** → state-machine drift; fail loud (`FLAG_PHASE_UNKNOWN`),
     touch nothing.

   `HEAD == flag.CommitSHA` is **not** a recovery discriminator anywhere — the old
   headSHA-reconcile/self-heal segment inside `recoverFromFlag` was unreachable for every
   producible flag phase and was **deleted** (STATBUS-039). The legitimate self-heals live
   where the work can be verified: `resumeNewSb`'s container canary (every
   version-tracked service already at the flag's target, no pending migrations, health
   passing, row **not parked** — STATBUS-067/104/193 — → serve-proven `completed`) and the
   flagless `completeInProgressUpgrade` (observed-state-verified, then the full serve-proof
   tail: app up → health gate → maintenance off → window lift → `completed`, STATBUS-192). The
   binary check is the tri-state `verifyBinaryGroundTruth`: `git merge-base --is-ancestor`
   exit 0 → at/descendant; exit 1 (both commits resolved, ancestry definitively absent) →
   **Behind** — the only verdict that licenses a restore; **any other git error** (exit 128
   on a shallow/pruned clone, spawn failure, timeout) → **Unknown** → forward, never a
   restore on clone-state evidence. Restores are additionally serialized on the upgrade
   flock at `recoveryRollback` (a concurrent recovery actor yields instead of racing the
   rsync), and every flag-file unlink happens while holding the flock it removes.

This runs every time the process starts (including every systemd restart) and must leave
the server consistent before the main loop ticks.

### One principled path, two terminal tiers

On a forward failure, **the observed state decides what runs** (STATBUS-039). At-or-past-target
(and unverifiable) failures never restore: the row stays `in_progress` with the failure
stamped non-terminally on `error` (`"forward step failed: <err>; ground truth <verdict> —
no rollback, will resume forward on the next recovery pass"`), and the next pass — systemd
restart or `./sb install` — retries forward. Only a **confirmed-behind** (`cannot-reach-new`) verdict runs the
restore pipeline, and then the row ends in one of two tiers. The operator-facing `error`
narrative names the path that ran: a death during resume with a behind verdict reads
`"UPGRADE_DIED_DURING_RESUME: … ground truth is behind target (<reason>); rolled back to
this upgrade's own snapshot. Re-run via ./sb install once the cause is addressed."`; a
step failure with a behind verdict reads `"forward failed: <err>; auto-restored from
snapshot"`. Either way the terminal is one of:

- `rolled_back` — snapshot restored cleanly; **healthy at the old version**.
- `failed` — the restore **also failed** (or this upgrade's recorded snapshot is missing —
  the identity-keyed restore never substitutes another backup); **needs hands-on recovery**.

**Why no operator override.** The canonical hard wedge (SIGKILL between a migration's
outer-transaction commit and the `db.migration` INSERT) verdicts **Behind** — the
migration's row never landed, so `db.migration` max < on-disk max — and re-attempting
forward fails on "relation already exists"; restore is the only path to a coherent
terminal state there, and the observed state selects it. Conversely an at-target box (the rune
shape: everything landed except bookkeeping) verdicts **AtTarget** and is forbidden from
restoring. The decision is the observed state's, not a mode — a `forward`-only or `restore`-only
operator switch would let an operator wedge (or wipe) their own system. Both `./sb upgrade
service` and `./sb install`'s crashed-upgrade dispatch run the same algorithm via the same
code — identical decisions, no surprise divergence.

### systemd guardrails (single unit)

`statbus-upgrader@$USER.service` (`ops/statbus-upgrader.service`) is `Type=notify`. Relevant
knobs:

- `WatchdogSec=120` — the service pings `WATCHDOG=1` from the main goroutine and a
  progress-gated ticker covers the multi-minute post-swap tail. A genuinely hung step stops
  advancing → the ticker stops pinging → systemd reaps and restarts within ~120s.
- `TimeoutStartSec=120` — bounds only the cheap init before `READY=1`; DB-size-scaled work
  runs in the active phase under `WatchdogSec`.
- `TimeoutStopSec=15min` — a `systemctl stop` sends SIGTERM; the service's handler cancels
  the upgrade context, firing the deferred `rollback()` (a Norway-sized `pg_restore` can
  take 5–10 min). A long-but-clean stop beats a fast-but-corrupted one. **This is exactly
  why nothing may pre-stop the service around an install**: the deploy scripts never issue
  `systemctl stop` (STATBUS-040 dedicated-host tool, STATBUS-041 cloud tool), and install's own
  takeover of a crash-looping unit is SIGKILL-class — no handler runs, no rollback fires.
- `StartLimitIntervalSec` / `StartLimitBurst` — this cap guards **repeated daemon-start
  failures only** (e.g. the DB is down at boot, so the service can't reach `READY=1`). It is
  **not** an upgrade-retry budget: under the one-shot model an upgrade runs once and is never
  auto-retried, so the burst is set small — large enough to ride out a transient DB restart,
  tight enough that a wedged *start* surfaces in minutes. Recovery from a tripped cap is
  `systemctl --user reset-failed` + restart, or `./sb install`.

## Binary-staleness self-recovery

Every `./sb` invocation runs through `stalenessGuard` (`cli/cmd/root.go`,
`rootCmd.PersistentPreRun`) before any subcommand. It compares the binary's compile-time
commit (set via ldflags from `git rev-parse HEAD` at build time) against the worktree's
`cli/` tree via `git diff --quiet <commit> -- cli/`. If they disagree the binary is "stale"
— running old logic against a newer source tree.

### Self-heal carve-out

A small set of recovery commands carry `Annotations["selfheal"] = "true"`:

- `install` — the documented operator entrypoint for first-install, repair, dispatch.
- `upgrader` — the systemd unit's entrypoint; without self-heal it crash-loops on stale.
- `upgrade apply-latest` — the deploy-workflow target, invoked unattended over SSH.

The rule: **a command that exists to recover from a wedged installation must not require the
very wedged binary to be hand-rebuilt first.** Destructive ops (`migrate up`, `db delete-db`,
`users create`) intentionally stay hard-fail — their job is mutation, not recovery, and on a
stale binary they would mutate with the wrong logic.

When a self-heal command hits the staleness case, `freshness.RebuildAndReexec`
(`cli/internal/freshness/rebuild.go`) runs `make -C cli build` (5-minute budget), then
`syscall.Exec`s into the freshly-built `./sb` with the original argv plus
`_SB_SELFHEAL_ATTEMPT=1`. The new process re-enters `stalenessGuard`; if freshness still
fails, the env var trips a recursion guard and the process exits 69 with a manual-rebuild hint.

### Fail-fast audit

Every condition the staleness layer can encounter has a documented, actionable outcome.

| Condition | Outcome | Why |
|---|---|---|
| `commitSHA == ""` (built without ldflags AND not from a clean git tree) | exit 69 with the toolchain-free release-binary rescue path | Binary has no identity to rebuild against |
| Stale + selfheal command + first attempt | rebuild + re-exec | Recovery commands must work from wedged state |
| Stale + selfheal command + `_SB_SELFHEAL_ATTEMPT=1` set | exit 69 with manual-rebuild hint | Single-attempt contract |
| Stale + non-selfheal mutating command | exit 69 with stale diagnostic | Destructive ops must not auto-modify with old logic |
| Stale + read-only command (`psql`, `db status`, `upgrade list`) | WARN, proceed | Reads tolerate slight drift |
| `make -C cli build` fails | rebuild error → exit 69 | Cannot recover automatically |
| 5-minute build timeout | timeout error → exit 69 | Likely runaway build |
| `syscall.Exec` fails | exec error → exit 69 | Post-swap flag is set so a manual `./sb install` resumes from the flag |

## Harness-only fault injection

Recovery is validated by deterministic fault injection at named sites in production code.
The call sites are no-ops costing one `os.Getenv` read each unless the harness activates
them. **Operators must never set these variables.**

### The three primitives (`cli/internal/inject`)

- **`inject.KillHere(name)`** — `os.Exit(137)` when `STATBUS_INJECT_AT` matches (137 mirrors
  shell SIGKILL status 128+9, so assertions can distinguish "killed at the intended site").
- **`inject.ErrorHere(name) error`** — returns a named injected error when active; `nil`
  otherwise. Drives recovery through error branches real flakiness can't reach.
- **`inject.StallHere(name)`** — blocks while `STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE`
  exists; returns once the harness removes the file. Used for concurrent-detection scenarios
  and as a building block for externally-triggered SIGKILL at a precise pipeline point.

### Activation envelope

`inject.Validate()` runs at the top of `cmd.Execute` before any subcommand dispatches.
Inconsistent combinations exit 2 with a diagnostic — the harness cannot silently
misconfigure into a vacuous "pass".

| `STATBUS_INJECT_AT` | `_STALL_UNTIL_REMOVED_FILE` | Verdict |
|---|---|---|
| unset | unset | Valid (production run) |
| unset | set | REJECT — file without class |
| set, unknown class | any | REJECT — unknown class name (typo protection) |
| set, kill class | unset | Valid |
| set, kill class | set | REJECT — file set for non-stall class |
| set, error class | unset | Valid |
| set, error class | set | REJECT — file set for non-stall class |
| set, stall class | unset | REJECT — stall requires release file |
| set, stall class | set | Valid |

### Naming discipline

Each class names the real-world failure being simulated, not the code site. Format:
`<real-world-cause>-<phase>-<detail>`. A scenario author reads the name and knows what is
being simulated without reading the code where the primitive fires.

### Registered classes

| Class | Kind | What it simulates |
|---|---|---|
| `killed-by-system-during-preswap-backup` | kill | OS/orchestrator kills the upgrade while taking the pre-upgrade DB snapshot |
| `killed-by-system-during-preswap-checkout` | kill | killed during `git checkout` of the target commit |
| `killed-by-system-during-binary-swap` | kill | killed during `replaceBinaryOnDisk` |
| `killed-by-system-during-individual-migration-execution` | kill | killed inside a single migration's outer transaction (rolled back by Postgres) |
| `killed-by-system-between-migrations` | kill | killed in the loop body between two migrations (state recorded, partial) |
| `migrate-subprocess-killed-after-commit-before-recorded` | stall | **in-process recovery.** Stalls the migrate subprocess just after a migration's transaction committed. Since skvfnn the `db.migration` row commits in that transaction, so the box is at the new version when the harness SIGKILLs the **subprocess**; `newSbUpgradingFailure` checks the position: with the upgrade's later migrations still pending it is behind and restores the snapshot (row `rolled_back`); with none pending it is at the new version and resumes forward (row `completed`). (The class name keeps the wording of the commit↔record window it was made for, which no longer exists.) |
| `upgrade-service-parent-killed-after-commit-before-recorded` | stall | **next-install recovery.** Same stall point, but the harness SIGKILLs the **upgrade-service parent**. The flag is left behind and the row stays `in_progress`, with the migration and its `db.migration` row committed together. Recovery (`recoverFromFlag`) restores the snapshot when the interrupted resume finds the box behind (row `rolled_back`); nothing is re-applied. |
| `killed-by-system-during-container-restart` | kill | killed mid-`docker compose up` during postswap restart |
| `killed-by-system-during-builtin-rollback` | kill | killed while the built-in rollback pipeline is running |
| `service-startup-slower-than-systemd-unit-timeout` | stall | upgrade-service startup blows past `TimeoutStartSec`; systemd SIGTERMs before `READY=1` |
| `migration-slower-than-systemd-unit-timeout` | stall | a single migration's SQL exceeds the unit's remaining timeout budget |
| `concurrent-install-attempted-during-migrate-up` | stall | first install holds inside `migrate.runUp`; a second install must hit probe 2 (live-upgrade refusal) |
| `migration-deadlocks-with-running-worker-holding-table-lock` | stall | a worker session holds AccessShareLock; the migration's CREATE/DROP INDEX needs AccessExclusiveLock; the lock manager parks the migration. Asserts the upgrade does NOT hang |
| `install-flag-released-without-clean-handoff-detected-as-stale` | external | install exits cleanly but doesn't release the flag; the service's next tick observes a dead-holder flag and treats it as a crashed install |
| `service-watchdog-timeout-during-db-reconnect-after-container-restart` | stall | the reconnect loop runs without `WATCHDOG=1` pings; a long reconnect gets SIGABRTed. The fix pings the watchdog from inside the loop |
| `advisory-lock-attempted-before-db-ready-after-container-restart` | external | the DB container is still restarting when the service tries its first advisory lock; the attempt fails and exits 42; systemd restarts after backoff |
| `seed-restore-runs-on-populated-database-destroying-data` | stall | **DATA-LOSS GRADE.** the install routes to seed-restore against a populated DB; `pg_restore` of the seed silently destroys rows. The scenario asserts data survives |

The two canonical-case classes are **stall** variants rather than in-process `os.Exit`s on
purpose: a real signal-induced termination (`WIFEXITED=0`, `WTERMSIG=SIGKILL`,
`Result=signal`) is observably different from a Go-runtime `os.Exit`, and the production
wedge being validated is the real-signal case. The registry is the single source of truth —
adding a class name is the only operation that makes a new injection point valid.

## Git checkout and rollback pointer maintained by install/upgrade

An installed release is checked out at a detached, fixed commit. The release tag names that
commit, and `git describe --exact-match HEAD` reads it back. `install.sh` does not create a
local `current` branch because a tag is not a branch to track. The canonical "currently
running" answer comes from `./sb --version` or `public.upgrade.state='completed'`.

The machinery keeps one local-only per-host state branch, never pushed to origin:

- **`pre-upgrade`** — written by `executeUpgrade` before destructive steps. Freezes "the
  version BEFORE the upgrade started", stays put through the upgrade, advances on the next
  one. Acts as the rollback fallback ref when the explicit `previousVersion` doesn't resolve
  (e.g. upstream tag pruning). See `restoreGitStateFn`.

The branch is slot-implicit: each multi-tenant slot on niue has its own `~/statbus/.git`,
so the same name on two slots refers to two independent pointers. It is unrelated to the
retired remote deploy-branch transport; candidate delivery now uses named workflow dispatches,
channel discovery, and operator commands.

## Design principle: silent soft-warnings are forbidden

A soft-swallowed warning (a `Note:`/`Notice:` printed but not acted on) is an operator lie:
the system claims partial success while leaving state inconsistent. In the upgrade/install
paths this manifests as a `WARN: state transition matched 0 rows` that does nothing — the
operator's admin UI or DB row is then silently wrong.

Every failure that violates an expected invariant MUST either:

1. Fail fast with a named `INVARIANT <NAME> violated: …` message (and, where applicable,
   write a support bundle so SSB can diagnose remotely), or
2. Propagate the error up the call stack to the operator-facing exit path.

Logging a warning and continuing is never acceptable at a state-transition site. The only
acceptable "continue" is when the failure is explicitly cosmetic (e.g. an optional
`system_info` key) — and even then the log line must be a WARN with a clear explanation of
why continuation is safe, not a silent swallow.

## Operator-facing symptoms and recovery

| Symptom | What happened | Recovery |
|---|---|---|
| "Upgrade in progress: PID X is running. Wait for it to complete." | The upgrader is genuinely executing an upgrade right now. | Wait. Monitor with `journalctl --user -u 'statbus-upgrader@*' -f`. |
| "Another ./sb install is already running: PID X." | A second operator/script started install while another install was going. | Wait for the other invocation to finish, then retry. |
| "Prior {upgrade,install} crashed … PID X is no longer alive but the flag file remains." | Holder process died mid-run (OOM, kill, crash). | Re-run `./sb install` — it detects the stale flag (StateCrashedUpgrade), calls `RecoverFromFlag` (service → reconcile DB row; install → just remove file), and continues. No separate recovery command. |
| "Upgrade flag file present but unreadable" | JSON corruption or incompatible schema. | Inspect `~/statbus/tmp/upgrade-in-progress.json`. If truly garbage, remove it and start the service so `recoverFromFlag` operates cleanly next cycle. |
| `public.upgrade.state='rolled_back'` | An upgrade failed fast and the snapshot restored. | Server is healthy at the old version. Investigate the `error` column, fix the cause, reschedule. |
| `public.upgrade.state='failed'` | An upgrade failed fast **and the restore also failed**. | Hands-on recovery required. Read the `error` column + `journalctl`; the pre-upgrade snapshot is at `backup_path`. |
| "`<version>` was not scheduled: it is failed / dismissed / parked, and only a named operator may schedule it again." | A failed, dismissed, or parked candidate is re-armed only by a named operator (STATBUS-382), so no automatic path loops on a release that already stopped. Over ssh there is no terminal to prompt for the name. | Once the cause is fixed: `./sb upgrade schedule <version> --operator "<your name>"`. A failed row that retained a backup is re-attempted with `./sb install` instead. |

What the mutex does **not** cover: operator crash mid-install (SSH drop) leaves a dead-PID
flag — re-running `./sb install` (or the idempotent `./cloud.sh install <server>`) reconciles
it. (`text-file-busy` on the `./sb` binary is a non-issue by construction: every replacement
path is an atomic rename — `install.sh` curls to `sb.tmp` and `mv`s, the build-from-source
path `mv`s `sb-linux-amd64` over — so the running process keeps its old inode. The deploy
scripts deliberately never stop the service around an install; `systemctl stop` is SIGTERM,
which an in-flight upgrade answers with a rollback — the deploy-stop footgun removed in
STATBUS-040/-041.)

## Related

- [`doc/db/table/public_upgrade.md`](db/table/public_upgrade.md) — authoritative `public.upgrade` column + constraint reference.
- [`doc/install-statbus.md`](install-statbus.md) — where `install.sh` lives and how `--channel <stable|prerelease|edge>` resolves a version.
- [`doc/CLOUD.md`](CLOUD.md) — fleet-level deployment flow via GitHub Actions.
- [`doc/DEPLOYMENT.md`](DEPLOYMENT.md) — single-instance install and service management.
- [`doc/upgrades.md`](upgrades.md) — operator runbook: troubleshooting, log locations, manual triggers.
### Rollback schema-floor and cleanup phases

A rollback runs no migration. An upgrade V14 -> V18 has two ways out, forward
to V18 or back to V14, and nothing of V18 runs on the way back (k7ajs4). After
the snapshot restore and the database-only start, the rollback checks that the
restored `db.migration` equals the migration set in the source commit's
`migrations/` (`Checking the restored db.migration ... ok`). The snapshot is
V14's database, so they are equal by construction.

`rollback-schema-floor-failed` (named for the retired floor replay) is the hold
when they differ: the progress log names every version recorded but not in the
source and every source version not recorded (`ROLLBACK_MIGRATION_SET_MISMATCH`).
It retains the target tree, target binary, snapshot identity, maintenance
barrier, and SQL read-only barrier. Automatic service starts hold alive-idle;
`./sb install` deliberately re-restores the snapshot and checks again.

`rollback-clients-live` retains the same recovery assets and barriers when the
database-only rollback start observes `app`, `worker`, or `rest` alive. It records
`ROLLBACK_FAILED_SERVICES_NOT_STOPPED`, stops the existing clients in place,
positively verifies them stopped, returns before source restoration or any serving
start, and stays daemon alive-idle. Inspect any client that could not be confirmed
stopped, then run `./sb install` for the deliberate retry.

`rollback-restore-failed` is the durable restore/route failure hold. The marker
records `ROLLBACK_FAILED_DB_RESTORE` plus the exact error outside the database
volume, so classification survives even when PostgreSQL is unavailable and the
terminal row cannot be written. No serving container starts from this path. The
daemon stays alive-idle until a human repairs the cause and runs `./sb install`.

`rollback_finishing` means the pending row is already durable. Recovery is
cleanup-only: commit `rolled_back`, clear pending, remove the held marker, then
publish `sb.old` last. Observed migration state may never route either phase
back into forward recovery.
