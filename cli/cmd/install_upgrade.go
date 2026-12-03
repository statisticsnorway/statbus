package cmd

import (
	"context"
	"fmt"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/install"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// dispatchInstallState runs the terminal-state dispatch for runInstall.
// Returns (handled, err): handled=true means the caller should return err
// immediately (either the error or nil on success); handled=false means
// the state has no terminal dispatch and runInstall should fall through
// to acquireOrBypass + the step-table.
//
// Called twice in runInstall: once on the initial Detect result, and a
// second time after runCrashRecovery re-detects the state. Keeping the
// dispatch logic in one place avoids duplicating the error strings across
// the two call sites.
func dispatchInstallState(projDir string, state install.State, detail *install.Detail) (bool, error) {
	return dispatchInstallStateWithLock(projDir, state, detail, nil)
}

func dispatchInstallStateWithLock(projDir string, state install.State, detail *install.Detail, adopted *upgrade.FlagLock) (bool, error) {
	switch state {
	case install.StateLiveUpgrade:
		if detail.Flag != nil {
			if detail.Flag.Holder == upgrade.HolderInstall {
				return true, upgrade.LiveInstallHolderRefusal(detail.Flag)
			}
			return true, fmt.Errorf("upgrade in progress (%s, started %s); wait for it to finish",
				detail.Flag.Label(), detail.Flag.StartedAt.Format(time.RFC3339))
		}
		return true, fmt.Errorf("upgrade in progress; wait for it to finish")
	case install.StateScheduledUpgrade:
		// ck1crs: without internet the scheduled upgrade cannot download its
		// ./sb and images. The install repairs the box as it is instead, and
		// its completion supersedes the scheduled row with that reason
		// (completeInstallUpgradeRow), so ./sb install heals in one run.
		if err := probeScheduledUpgradeUpstream(); err != nil {
			fmt.Printf("The scheduled upgrade cannot run: %v.\nRepairing this installation as it is; the scheduled upgrade will be superseded. Schedule it again once the internet is back.\n", err)
			return false, nil
		}
		return true, runInlineUpgradeScheduledWithLock(projDir, detail, adopted)
	case install.StateRestoreReattemptable:
		return true, runInlineRestoreReattemptWithLock(projDir, detail, adopted)
	case install.StateLegacyNoUpgradeTable:
		return true, fmt.Errorf("pre-1.0 install detected (public.upgrade table absent). Automatic upgrade from pre-1.0 is not yet implemented (tracked as #65.6). Contact support or follow the manual upgrade path in doc/CLOUD.md")
	}
	return false, nil
}

// runInlineUpgradeScheduled dispatches StateScheduledUpgrade through the
// same executeUpgrade pipeline the upgrader uses. It is called from
// runInstall when install.Detect finds a pending scheduled row.
//
// The scheduled row is claimed atomically inside ExecuteUpgradeInline (UPDATE
// with state='scheduled' guard). If a running upgrader's scheduled
// picker won the race between install.Detect and this call, the claim
// returns zero rows affected and this function surfaces a clear error — the
// operator can re-run ./sb install once the other path finishes.
//
// This path reuses a proven inherited install lock when install.sh handed one
// across. Otherwise executeUpgrade acquires its own HolderService flag before
// destructive work. In both cases writeUpgradeFlag transitions the held record
// to service ownership without opening a lock gap.
// inlineDispatchHasPendingAtOrBelowFloor, inlineDispatchMigrateToFloor, and
// inlineDispatchExecute are seams over the daemon-floor check, migration run,
// and inline dispatch itself, so tests can pin their ordering. The livedb
// fixture proves the real SQL/schema contract.
var inlineDispatchHasPendingAtOrBelowFloor = func(projDir string) (bool, error) {
	return migrate.HasPendingAtOrBelow(projDir, migrate.DaemonSchemaFloor)
}
var inlineDispatchMigrateToFloor = func(projDir string) error {
	sb := filepath.Join(projDir, "sb")
	return runCmdDirTimeout(projDir, upgrade.MigrateUpTimeout, sb, "migrate", "up", "--to", strconv.FormatInt(migrate.DaemonSchemaFloor, 10), "--verbose")
}
var inlineDispatchLoadConfig = func(ctx context.Context, svc *upgrade.Service) error {
	return svc.LoadConfigAndConnect(ctx)
}

// The default executor owns the arriving recovery boundary. Existing floor and
// inherited-lock seams retain their normal ordering before this executor.
var inlineDispatchReconcile = func(ctx context.Context, svc *upgrade.Service, afterRecovery func(string) error) error {
	return svc.ReconcileInterruptedForInline(ctx, afterRecovery)
}
var inlineDispatchClaim = func(ctx context.Context, svc *upgrade.Service, id int, commitSHA, displayName string) error {
	return svc.ExecuteUpgradeInline(ctx, id, commitSHA, displayName)
}
var inlineDispatchExecute = func(ctx context.Context, svc *upgrade.Service, id int, commitSHA, displayName string) error {
	if err := inlineDispatchReconcile(ctx, svc, func(projDir string) error {
		if err := restoreSettingsBeforeDetect(projDir); err != nil {
			return err
		}
		state, fresh, err := detectInstallState(projDir, version)
		if err != nil {
			return fmt.Errorf("re-detect after interrupted inline recovery: %w", err)
		}
		if state != install.StateScheduledUpgrade || fresh == nil || fresh.ScheduledRowID != int64(id) || fresh.TargetCommitSHA != commitSHA {
			return fmt.Errorf("scheduled candidate changed after recovery; leave it unclaimed and re-run the pinned candidate installer")
		}
		return nil
	}); err != nil {
		return err
	}
	return inlineDispatchClaim(ctx, svc, id, commitSHA, displayName)
}

func runInlineUpgradeScheduled(projDir string, detail *install.Detail) error {
	return runInlineUpgradeScheduledWithLock(projDir, detail, nil)
}

func runInlineUpgradeScheduledWithLock(projDir string, detail *install.Detail, adopted *upgrade.FlagLock) error {
	ctx := context.Background()
	svc := upgrade.NewService(projDir, true /* verbose */, version, commit)
	if onKubernetes() {
		if _, err := useKubernetesRuntime(svc); err != nil {
			return fmt.Errorf("crash recovery: %w", err)
		}
	}
	if adopted != nil {
		svc.AdoptFlagLock(adopted)
		defer adopted.Close() // Close only, preserving recovery metadata on abandoned paths.
	}
	defer svc.Close()
	if runtime.GOOS == "linux" {
		// Unit name for the per-dispatch NRestarts reset (STATBUS-039
		// review finding 2) — the inline path resets too, so the takeover
		// gate counts only the current upgrade on every dispatch route.
		svc.SetUnitInstance(resolveUpgraderInstance())
	}

	if err := inlineDispatchLoadConfig(ctx, svc); err != nil {
		return fmt.Errorf("load upgrade config: %w", err)
	}

	fmt.Printf("Dispatching scheduled upgrade id=%d to %s (commit %s)\n",
		detail.ScheduledRowID, detail.TargetDisplayName,
		upgrade.ShortForDisplay(detail.TargetCommitSHA))

	// STATBUS-441: ExecuteUpgradeInline's claim uses the NEW binary's claim
	// SQL, including claim_token from migration 20260923202403. A pre-382
	// schema therefore dies at the claim with SQLSTATE 42703 before the guarded
	// pipeline can apply its full migration delta. Bring the database only to
	// migrate.DaemonSchemaFloor here, using the same bounded boot-migrate
	// contract as the daemon and crash-recovery paths. The floor is the declared
	// schema on which this binary's upgrade SQL may operate and currently includes
	// 20260923202403, so it supplies claim_token without applying later target
	// migrations before the upgrade's serialization and snapshot boundary. The
	// full target delta remains inside executeUpgrade's Migrations step. Avoid a
	// no-op migrate subprocess because it still runs post_restore.sql outside the
	// guarded upgrade pipeline. If the pending check fails, fail closed by
	// retaining the previous behavior and running the floor migration.
	pendingAtOrBelowFloor, pendingErr := inlineDispatchHasPendingAtOrBelowFloor(projDir)
	if pendingAtOrBelowFloor || pendingErr != nil {
		fmt.Println("Bringing the database schema up to the daemon floor before the upgrade claim ...")
		if err := inlineDispatchMigrateToFloor(projDir); err != nil {
			return fmt.Errorf("migrate the database schema to the daemon floor before the scheduled upgrade claim: %w", err)
		}
	}

	if err := inlineDispatchExecute(ctx, svc, int(detail.ScheduledRowID), detail.TargetCommitSHA, detail.TargetDisplayName); err != nil {
		return err
	}
	restartUpgradeService(projDir)
	return nil
}

// runInlineRestoreReattempt handles StateRestoreReattemptable (STATBUS-111): a
// prior rollback's DB restore broke (row state='failed' with a retained
// backup_path), so the operator's `./sb install` REPLAYS the interrupted
// restore rather than dead-ending at the idempotent step-table. Human-gated by
// construction — only this ladder originates the replay because the restore-
// broke terminal removed the old marker. After the row is re-authorized under
// both locks, the replay writes a new marker so a crash in that already-
// authorized attempt remains recoverable.
//
// It prints the operator LEGEND/FORECAST (STATBUS-111 Part 2): what happened,
// what is being done, and — on success — the forward path (report + try a LATER
// release; NEVER re-schedule the same version, a hard failure repeats).
func runInlineRestoreReattempt(projDir string, detail *install.Detail) error {
	return runInlineRestoreReattemptWithLock(projDir, detail, nil)
}

func runInlineRestoreReattemptWithLock(projDir string, detail *install.Detail, adopted *upgrade.FlagLock) error {
	ctx := context.Background()

	// The daemon owns a session-level advisory lock for its lifetime. Quiesce
	// the unit before ReattemptRestore takes the conflicting transaction lock
	// used by claimScheduledUpgrade. This is serialization setup, before any
	// app/worker/rest/db stop. A concurrent second install may run the same
	// quiesce, but it loses the replay-marker flock below; its defer must not
	// restart the daemon while the winning install still owns that flock.
	var restartIfEnabled func()
	if runtime.GOOS == "linux" {
		instance := resolveUpgraderInstance()
		if instance != "" {
			restartIfEnabled = stopRestartUpgradeUnit(projDir, instance, adopted != nil)
			defer func() {
				if upgrade.IsFlockHeld(projDir) {
					fmt.Printf("Restore re-attempt: another install still owns the upgrade flock; leaving %s stopped for that owner to restart.\n", instance)
					return
				}
				restartIfEnabled()
			}()
		}
	}

	svc := upgrade.NewService(projDir, true /* verbose */, version, commit)
	if onKubernetes() {
		if _, err := useKubernetesRuntime(svc); err != nil {
			return fmt.Errorf("crash recovery: %w", err)
		}
	}
	if adopted != nil {
		svc.AdoptFlagLock(adopted)
		defer adopted.Close() // Close only, preserving recovery metadata on abandoned paths.
	}
	defer svc.Close()
	if runtime.GOOS == "linux" {
		svc.SetUnitInstance(resolveUpgraderInstance())
	}
	if err := svc.LoadConfigAndConnect(ctx); err != nil {
		return fmt.Errorf("load upgrade config: %w", err)
	}

	// LEGEND / where-you-are.
	fmt.Printf("A previous upgrade's rollback did not finish restoring the database (row id=%d).\n"+
		"Re-attempting the restore from the retained snapshot (this is what `./sb install` does here)...\n",
		detail.ReattemptRowID)

	if err := svc.ReattemptRestore(ctx, detail.ReattemptRowID); err != nil {
		return restoreReattemptFailure(err, projDir)
	}

	// FORECAST (success): healthy at the OLD version. Do NOT re-schedule the same
	// version — a hard failure repeats. Point forward at `./sb upgrade check`.
	fmt.Println()
	fmt.Println("Restore complete — the system is running normally on the previous version.")
	fmt.Println("  The upgrade that failed has been rolled back. To move forward:")
	fmt.Println("    • Find a newer release:  ./sb upgrade check")
	fmt.Println("    • The version that failed will fail the same way — try a LATER release when one is available.")
	restartUpgradeService(projDir)
	return nil
}

// restartUpgradeService kicks the upgrader's systemd unit after a
// successful inline upgrade so the long-running upgrader loads the new binary
// and migrations. Without this, the running upgrader keeps the pre-upgrade
// code in memory (R3) until someone restarts it manually. It goes through the
// shared submitUpgraderAction (upgrader.go) — the same start/stop
// implementation the `sb upgrader` commands use — and resolves the unit
// through resolveUpgraderInstance so a pre-527 box's legacy unit is kicked too.
//
// Best-effort: non-Linux, non-systemd, and missing-instance cases are silent
// no-ops. If the upgrader is not currently active we do NOT start it — an
// operator may have stopped it deliberately, and `./sb install` should not
// resurrect it. Restart errors log a warning but do not fail the install.
func restartUpgradeService(projDir string) {
	if runtime.GOOS != "linux" {
		return
	}
	instance := resolveUpgraderInstance()
	if instance == "" {
		return
	}
	if !upgraderUnitActive(instance) {
		return // not active — leave it alone
	}
	fmt.Printf("Restarting the upgrader (%s) to pick up new binary/migrations.\n", instance)
	if err := submitUpgraderAction(instance, "restart", false); err != nil {
		fmt.Printf("Warning: restarting the upgrader failed: %v (upgrade succeeded; start it with ./sb upgrader start)\n", err)
	}
}

// runCrashRecovery reconciles a crashed upgrade (StateCrashedUpgrade).
// The dead PID's kernel flock was released automatically by fd teardown;
// the on-disk JSON at tmp/upgrade-in-progress.json survives as the
// audit/reconciliation cue. RecoverFromFlag reads that JSON, updates the
// corresponding public.upgrade row to its terminal state, and removes
// the flag file. Safe to call concurrently — idempotent on a missing
// flag.
//
// After recovery the caller MUST re-run install.Detect before dispatching:
// recovery may have surfaced a freshly-scheduled row, restored the
// previous version on disk, or left the install otherwise consistent.
//
// PART 1 (engineer audit task #3 Q3): the looping upgrader unit must be
// stopped before recovery. NO/rune wedged because the systemd unit's
// auto-restart kept re-running the SAME flag-resume loop every ~2 min;
// even with the dead PID's flock released, the next restart re-acquired
// it and re-tripped the same WatchdogSec on the resumed upgrade. Recovery
// invoked by `./sb install` must STOP that loop so we can take the flock
// uncontested, do the work outside WatchdogSec, and then hand the unit
// back ONLY if it was enabled to begin with.
//
// PART 2 (engineer audit Q3 / scenarios 21+27): the prior in-flight
// upgrade can legitimately leave the db container stopped (preswap
// backup's volume rsync needs pg quiesced; post-swap intermediate state
// before applyNewSbUpgrading brings it back). On that legitimate state,
// EnsureDBReachable refuses with a category-3 diagnostic — but the right
// move is to `docker compose start db` the EXISTING container (not
// recreate it via `up -d`, which is still forbidden per rc.66 → rc.67)
// and retry. Refusal stays reserved for the "container is gone or stays
// unreachable after start" case, which IS the operator-investigate path.
//
// STATBUS-180: the daemon restart closure used to fire in THIS function's own
// defer — i.e. before the caller re-detects state and dispatches the
// same-dispatch re-attempt (StateRestoreReattemptable → ReattemptRestore).
// That re-attempt's own pre-restore `docker compose stop` raced the freshly-
// started daemon's boot-migrate check against the DB it was mid-teardown on
// (benign, self-healing, but a real timing window + a stray NRestarts tick +
// a FAILURE journal line). The architect's ruling (STATBUS-180 comment #1):
// hoist the closure to the caller via the restartIfRecovered out-param below,
// so the DISPATCH LADDER fires it deferred at its own conclusion — after any
// same-dispatch re-attempt has already stopped/restored the DB, never before.
// restartIfRecovered may be nil (callers that don't need the hand-up); when
// non-nil, this function sets *restartIfRecovered to the gated closure iff
// `recovered` ends up true (unchanged semantics: recovered=false leaves the
// unit stopped — a failed recovery must not resurrect a crash loop;
// wasEnabled=false stays the no-op closure stopRestartUpgradeUnit already
// returns) — it does NOT invoke the closure itself anymore.
func runCrashRecovery(projDir string, restartIfRecovered *func()) error {
	return runCrashRecoveryWithLock(projDir, restartIfRecovered, nil)
}

func runCrashRecoveryWithLock(projDir string, restartIfRecovered *func(), adopted *upgrade.FlagLock) error {
	ctx := context.Background()
	svc := upgrade.NewService(projDir, true /* verbose */, version, commit)
	if onKubernetes() {
		if _, err := useKubernetesRuntime(svc); err != nil {
			return fmt.Errorf("crash recovery: %w", err)
		}
	}
	if adopted != nil {
		svc.AdoptFlagLock(adopted)
		defer adopted.Close() // Close only, preserving recovery metadata on abandoned paths.
	}
	defer svc.Close()

	// An install's own marker (holder install, not a restart) whose process is
	// gone is the trace of an interrupted INSTALL: Ctrl-C, a dropped session,
	// a reboot. Nothing was being upgraded, and on a first install no
	// container or database may exist yet. It is settled here, before any
	// upgrade recovery work (config regeneration, database route, migrations):
	// RecoverFromFlag removes it under the marker's own flock, which needs no
	// database. The install then continues where it stopped.
	if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil &&
		flag.Holder == upgrade.HolderInstall && flag.Trigger != "restart" {
		if err := svc.RecoverFromFlag(ctx); err != nil {
			return fmt.Errorf("crash recovery: %w", err)
		}
		if after, aerr := upgrade.ReadFlagFile(projDir); aerr == nil && after == nil {
			fmt.Println("The previous install was interrupted; continuing it.")
			return nil
		}
	}

	// PART 1: stop the looping upgrader unit before any recovery work.
	// stopRestartUpgradeUnit captures is-enabled, runs `systemctl --user
	// stop` + `reset-failed`, and returns a closure that restarts the
	// unit iff it was enabled when we entered. STATBUS-180: the closure is
	// handed UP to the caller via restartIfRecovered (below) rather than
	// invoked here — the caller fires it deferred at dispatch conclusion, so
	// a same-dispatch re-attempt's own DB teardown never races the daemon's
	// boot-migrate. Gated the same as before: only when `recovered` ends up
	// true (never on an early-return error that leaves recovered false).
	var restartIfEnabled func()
	recovered := false
	if runtime.GOOS == "linux" {
		instance := resolveUpgraderInstance()
		if instance != "" {
			restartIfEnabled = stopRestartUpgradeUnit(projDir, instance, adopted != nil)
			// A recovery that completes a rollback ends this process with exit
			// 75 inside the Service, which skips every defer here: start the
			// unit from the Service right before that exit (pzrav8).
			svc.SetBeforeRolledBackExit(restartIfEnabled)
			if restartIfRecovered != nil {
				defer func() {
					if recovered {
						*restartIfRecovered = restartIfEnabled
					}
				}()
			}
		}
	}

	// A completed park retreat normally carries RetreatedToSourceAt. If that
	// final atomic marker write failed after the source stack was restored, the
	// marker is stale but the serving era is still authoritative. Observe the
	// stack BEFORE checking out the target tree so the un-park below can recover
	// that truthful source-era state instead of treating a missing marker as an
	// era-refused park.
	sourceEraObserved := false
	if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil && flag.Holder == upgrade.HolderService && flag.ID != 0 && !flag.HasRetreatedToSource() {
		if era, eraErr := svc.ServingEra(ctx); eraErr == nil && era == upgrade.ServingEraSource {
			sourceEraObserved = true
			fmt.Printf("crash recovery: serving stack is positively source-era despite a missing retreat marker; reconciling the stale marker as a completed retreat.\n")
		} else if eraErr != nil {
			fmt.Printf("crash recovery: could not prove source-era serving for the unmarked park retreat; retaining ordinary recovery handling: %v\n", eraErr)
		}
	}

	// Restore the target working tree before config-generate + boot-migrate,
	// for FORWARD recovery phases ONLY (post_swap / resuming) — mirror
	// Service.Run's gate (STATBUS-060 + STATBUS-061 part ii). executeUpgrade
	// defers the target checkout to the recovery boot so the OLD binary never
	// materializes target-compose; on the inline syscall.Exec resume the tree
	// may still be the source's. A forward resume needs the target tree BEFORE
	// config-generate (emits target keys) and BEFORE boot-migrate-up below
	// (schema-skew guard). Idempotent if already at target; git checkout errors
	// on a bad ref. flag.CommitSHA is the upgrade target.
	//
	// A PreSwap flag is GATED OUT: it rolls back, and the rollback's
	// restoreGitState owns the tree (→ OLD). Checking out the target here would
	// advance the tree forward and make the boot-migrate below apply the TARGET
	// migrations to a DB about to be rolled back (git=OLD + schema=TARGET skew).
	if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag.IsServiceNewSbRecovery() {
		if err := runCmdDir(projDir, "git", "-c", "advice.detachedHead=false", "checkout", flag.CommitSHA); err != nil {
			return fmt.Errorf("crash recovery: git checkout target %s: %w", upgrade.ShortForDisplay(flag.CommitSHA), err)
		}
	}

	// Regenerate .env from .env.config so current-binary-expected keys
	// (e.g. COMMIT_SHORT added in rc.62) are present before EnsureDBReachable,
	// which uses .env's connection settings to verify the DB is reachable.
	if svc.Keeps(upgrade.ConcernConfig, "crash recovery: regenerate config") {
		if err := regenerateCrashRecoveryConfig(projDir, runCmdDir); err != nil {
			return fmt.Errorf("crash recovery: regenerate config: %w", err)
		}
	}

	// PART 2: connect-first, start-existing-on-fail, retry.
	//
	// Connect-only check (rc.67 trifecta fix). Operator-driven recovery
	// MUST NOT touch the container set with `docker compose up -d` — the
	// operator's binary's compose template may reference a different
	// image-tag scheme than what's actually running, so `up -d` would
	// silently swap the DB container to the operator's binary's image,
	// destroying resumeNewSb's containersAtFlagTarget self-heal
	// precondition. (Pre-rc.67 used EnsureDBUp here; that's the bug class
	// jo's 2026-04-28 deploy exposed.)
	//
	// But `docker compose start db` is the asymmetric-safe action: it
	// ONLY starts an existing stopped container — it never creates or
	// recreates. So on the legitimate "in-flight upgrade stopped db"
	// state (scenarios 21, 27), we can resume the container as-it-was
	// without touching its image tag. If the container is GONE (operator
	// `docker rm`-d it, or scenario diverged further), start errors
	// "no such service" and we fall through to EnsureDBReachable's
	// category-3 refusal — the real operator-investigate path.
	//
	// Both refusals are named (upgrade.OperatorRefusalError) and wrapped with
	// %w, so `./sb install` shows their remedy. rc.16's severed-proxy arc (run
	// 36468921894) got only the generic failure line: the start error was
	// formatted with %v and lost its identity.
	if err := svc.EnsureDBReachable(ctx); err != nil {
		fmt.Printf("crash recovery: DB not reachable, attempting `docker compose start db` (existing container, no recreate)…\n")
		if startErr := svc.StartDatabaseRouteServingMayRun(ctx); startErr != nil {
			return fmt.Errorf("crash recovery: %w", recoveryDBRouteRefusal(err, startErr, projDir))
		}
		if err := svc.EnsureDBReachable(ctx); err != nil {
			return fmt.Errorf("crash recovery: %w", recoveryDBRouteRefusal(err, nil, projDir))
		}
	}

	// Connect FIRST — moved ahead of the boot migrate (STATBUS-044 comment #6). Both
	// the un-park below and RecoveryBudgetGuard need a live DB connection, and both
	// must run BEFORE the boot migrate so a boot-migrate death self-counts against the
	// crash-resume budget (the r12 window where resume-time migrations actually run).
	if err := svc.LoadConfigAndConnect(ctx); err != nil {
		return fmt.Errorf("load upgrade config: %w", err)
	}
	// STATBUS-046 (architect option (a) + pin 1): `./sb install` is one of the two
	// deliberate un-park triggers. A PARKED row stays in_progress with its flag on
	// disk, so recovery reaches here — but resumeNewSb would SKIP it
	// (parked-skip) without this. Un-park (clear the marker + reset the death
	// budget) BEFORE the boot migrate + RecoverFromFlag so the deliberate resume
	// proceeds with a FRESH budget (and the guard below re-counts from 1). PARKED-ONLY:
	// a crashed-but-not-parked row keeps its count (so install-driven crash cycles
	// still park). Row-update only — never touches the flag handshake; RecoverFromFlag
	// keeps sole flag ownership. A self-resume never runs this path, so the machine
	// never un-parks itself.
	if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil && flag.Holder == upgrade.HolderService && flag.ID != 0 {
		// HARD-FAIL on error (STATBUS-046): the operator's deliberate ./sb install
		// must never silently no-op into a still-parked row that resumeNewSb
		// then skips — that would strand the box. An actionable stop is the correct
		// fail-fast.
		unparked, oldReason, uerr := svc.UnparkByID(ctx, flag.ID)
		if uerr != nil {
			return fmt.Errorf("crash recovery: %w", &upgrade.OperatorRefusalError{
				Class: upgrade.RefusalUnparkFailed,
				Text: fmt.Sprintf("could not clear the park marker for upgrade id=%d — "+
					"if this upgrade is parked, install cannot resume it; fix DB access and re-run %s", flag.ID, upgrade.InstallCommand(projDir)),
				Detail: uerr,
			})
		}
		if unparked {
			reason := oldReason
			if reason == "" {
				reason = "(no reason recorded)"
			}
			fmt.Printf("crash recovery: UN-PARKED upgrade id=%d (was parked: %s) — this install run grants ONE fresh attempt with a reset budget.\n", flag.ID, reason)

			// STATBUS-229: if this attempt's park restoration COMPLETED, the box is back
			// at the source version and nothing is in flight — the whole flag is stale,
			// not one more field of it. Remove it, and the scheduled row is then claimed
			// FRESH through the normal path instead of being "recovered": a genuinely
			// fresh attempt, which is what the un-park promises one line above.
			//
			// This is the third stale-field episode on one artifact, and the reason the
			// answer is removal rather than another repair. STATBUS-044 cleared Step,
			// then PriorDeathStep, because stale fields sabotaged the granted attempt;
			// 210 added a third (a blanked Phase) with the same effect — RecoverFromFlag
			// below read it as "died before the swap" and rolled the fresh attempt back.
			// Patching the phase would pick the fourth field to wait for.
			//
			// CONDITIONAL, AND THE CONDITION IS LOAD-BEARING — DO NOT SIMPLIFY THIS TO AN
			// UNCONDITIONAL REMOVE. A park whose restoration was REFUSED (the era guard
			// could not prove the box is at source; it stays dark at the target) leaves
			// the marker UNSET, and that flag truthfully describes a genuinely mid-upgrade
			// box. Removing it there would strand exactly the state RecoverFromFlag exists
			// to handle. The two park outcomes are different states and must stay
			// distinguishable; making them indistinguishable was 210's defect.
			//
			// ORDERING IS THE FIX: after the successful un-park, before RecoverFromFlag
			// below. Not earlier — the flag must SURVIVE the park window itself, since a
			// present flag plus a free flock is how `./sb install` discovers the parked
			// box and reaches this code at all.
			if flag.HasRetreatedToSource() || sourceEraObserved {
				removeRetreatErr := error(nil)
				if flag.HasRetreatedToSource() {
					removeRetreatErr = svc.RemoveFlagAfterRetreat()
				} else {
					removeRetreatErr = svc.RemoveFlagAfterSourceEra()
				}
				if rerr := removeRetreatErr; rerr != nil {
					fmt.Printf("crash recovery: warning — could not remove the completed-retreat flag for upgrade id=%d after un-park: %v (the fresh attempt will be treated as a recovery instead; re-run %s)\n", flag.ID, rerr, upgrade.InstallCommand(projDir))
				} else {
					// No local bookkeeping to update: `flag` is scoped to this if-statement,
					// and every downstream consumer (RecoveryBudgetGuard, the boot-migrate
					// deferral check, RecoverFromFlag) re-reads the flag FROM DISK. Removing
					// the file is therefore the whole handoff — they will each find nothing
					// in flight and let the scheduled row be claimed fresh.
					fmt.Printf("crash recovery: the parked attempt had already retreated to the source version — cleared its upgrade marker so this grant is a FRESH attempt, not a resumed one.\n")
				}
			} else if cerr := svc.ClearFlagStepHistory(); cerr != nil {
				// STATBUS-044 comment #6 (architect F2): UnparkByID reset the ROW's
				// recovery_attempts, but the flag's frozen Step + PriorDeathStep survive on
				// disk — a same-step-twice park would otherwise INSTA-RE-PARK the fresh
				// attempt at attempts==1, breaking the "one fresh attempt" contract. Clear
				// the flag's death history too (the unit is quiesced here → flock free).
				// Unchanged for the era-REFUSED park, which still has a real in-flight
				// upgrade to recover.
				fmt.Printf("crash recovery: warning — could not clear the flag's death history for upgrade id=%d after un-park: %v (a fresh attempt may re-park via same-step-twice; re-run %s)\n", flag.ID, cerr, upgrade.InstallCommand(projDir))
			}
		}
	}

	// STATBUS-044 comment #6 — count the crash-resume attempt BEFORE the boot migrate
	// and stamp StepBootMigrate on the flag so a death IN the boot migrate self-counts
	// (mirrors Service.Run). For a still-PARKED row it returns skip=true and we do NOT
	// re-run the killer migration; here the un-park above normally cleared the marker,
	// so the guard continues with the fresh budget. No-op (false) when there is no
	// service-held forward-recovery flag.
	skipBootMigrate := svc.RecoveryBudgetGuard(ctx)
	bootMigrate, err := recoveryBootMigrateRequired(projDir)
	if err != nil {
		return err
	}

	// Schema-skew guard (rc.65 structural fix). Mirrors Service.Run() —
	// bring the schema to HEAD before any RecoverFromFlag query touches
	// public.upgrade. Without this, recoveryRollback's SELECT on a
	// renamed column (rc.63 commit_canonical_naming migration) fires
	// SQLSTATE 42703 against an unmigrated schema. Idempotent.
	//
	// Bounded by the shared migrate timeout (STATBUS-012). The inline path
	// has no systemd watchdog (no NOTIFY_SOCKET → sdNotify no-ops), so the
	// gap here was UNBOUNDEDNESS: runCmdDir had no timeout at all.
	//
	// STATBUS-145: `--to DaemonSchemaFloor` — the crash-recovery boot-migrate
	// catches the schema up only to the daemon floor, NOT to HEAD. Pre-145 it
	// carried the full delta (post-swap exec hands off to a fresh `./sb install`
	// whose crash-recovery lands here); under 145 the delta runs at the guarded
	// applyNewSbUpgrading step. The operator's DELIBERATE install still applies
	// everything — the step-table Migrations step (cmd/install.go) stays apply-all;
	// only this crash-recovery pre-step is bounded to the floor. On timeout the
	// operator gets an actionable error; the conn is live now (LoadConfigAndConnect
	// ran above) but this path does not #14-terminate an orphan — the orphan
	// self-resolves on client-gone, or the next service start's boot-migrate
	// timeout handler reaps it.
	sb := filepath.Join(projDir, "sb")
	if !skipBootMigrate && bootMigrate {
		if err := runCmdDirTimeout(projDir, upgrade.MigrateUpTimeout, sb, "migrate", "up", "--to", strconv.FormatInt(migrate.DaemonSchemaFloor, 10), "--verbose"); err != nil {
			// STATBUS-017: symmetric to service.go's boot-migrate-up handler. A
			// service-held in-progress flag means the guard can't re-apply the
			// half-applied migration; defer to RecoverFromFlag (snapshot restore) below
			// instead of aborting crash recovery — aborting here boot-loops the
			// operator's `./sb install`. Keep the refuse for the no-flag / install-held
			// case (no recovery owner / no snapshot to restore).
			if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil && flag.Holder == upgrade.HolderService {
				fmt.Printf("crash recovery: boot migrate up failed but a service-held flag is present "+
					"(id=%d, phase=%q) — deferring to RecoverFromFlag (STATBUS-017): %v\n", flag.ID, flag.Phase, err)
				// fall through to svc.RecoverFromFlag below
			} else {
				return fmt.Errorf("crash recovery: boot migrate up: %w", err)
			}
		}
	}

	if err := svc.RecoverFromFlag(ctx); err != nil {
		recoveryErr := fmt.Errorf("crash recovery: %w", err)
		// STATBUS-147: a re-park on this deliberate un-park path is SAFE (the
		// parked-skip in RecoveryBudgetGuard + resumeNewSb makes every future
		// boot alive-idle by construction, unlike a genuinely broken recovery,
		// which must not resurrect a crash loop) and NECESSARY (the eventual fix
		// release can only arrive via schedule → NOTIFY → daemon claim, which
		// cannot happen with the unit down — the 144 argument verbatim: a dead
		// daemon can repair nothing). Re-read the park state — the flag survives
		// a park untouched, so its ID is still valid — and restart anyway when
		// parked; a non-park failure keeps the conservative no-restart arm below.
		// install's own non-zero exit is unchanged either way: the attempt did fail.
		if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil && flag.ID != 0 {
			parked, parkReason, perr := svc.UpgradeParkedReason(ctx, flag.ID)
			if shouldRestartAfterFailedRecovery(parked, perr) {
				fmt.Printf("crash recovery: upgrade %d re-parked (%s) — restarting the upgrader alive-idle regardless: parked-skip makes every boot safe by construction, and the upgrader must stay reachable to claim the eventual fix release.\n", flag.ID, parkReason)
				recovered = true
			}
		}
		return recoveryErr
	}
	recovered = true
	return nil
}

// regenerateCrashRecoveryConfig moves legacy secrets with the same function as
// ./sb config migrate (STATBUS-584), then regenerates through the installed
// ./sb, whose strict generate would otherwise refuse them.
func regenerateCrashRecoveryConfig(projDir string, run func(string, string, ...string) error) error {
	if _, err := config.MigrateSecrets(projDir); err != nil {
		return err
	}
	sb := filepath.Join(projDir, "sb")
	return run(projDir, sb, "config", "generate")
}

// An install-held marker only needs its stale mutex cleared. Boot-migrating
// here would create public.upgrade before install.Detect can recognize the
// unfinished first install; the install step table owns Seed and Migrations.
// Service-held upgrade flags still require the schema-floor migration before
// RecoverFromFlag queries their upgrade rows.
func recoveryBootMigrateRequired(projDir string) (bool, error) {
	flag, err := upgrade.ReadFlagFile(projDir)
	if err != nil {
		return false, fmt.Errorf("read recovery flag before boot migrate: %w", err)
	}
	return flag == nil || flag.Holder != upgrade.HolderInstall, nil
}

// shouldRestartAfterFailedRecovery is runCrashRecovery's STATBUS-147 decision,
// extracted pure so both branches are unit-testable without a live daemon/DB:
// restart the quiesced upgrader unit despite RecoverFromFlag's error ONLY when
// the row is genuinely PARKED (parked-skip makes every future boot alive-idle
// by construction) and the park-state read itself succeeded. Any other case —
// not parked, or the read failed — keeps the conservative no-restart arm: a
// genuinely broken recovery must not resurrect a crash loop.
func shouldRestartAfterFailedRecovery(parked bool, parkStateReadErr error) bool {
	return parkStateReadErr == nil && parked
}

// stopRestartUpgradeUnit is Part 1's primitive. It QUIESCES the (possibly
// looping) upgrader unit SIGKILL-class and returns a closure that restarts
// it iff it was enabled at entry. Callers defer the closure to fire only
// on successful recovery — see runCrashRecovery.
//
// SIGKILL-class, never SIGTERM (STATBUS-039 safe takeover). `systemctl
// stop` sends SIGTERM, and an in-flight upgrade process — old binary or
// new — catches TERM, cancels the upgrade context, and ROLLS BACK
// (newSbUpgradingFailure → rollback → restore). The unit's TimeoutStopSec=15min
// exists precisely because stop→rollback→pg_restore is real (a prior rune
// incident). The window is live even on the crashed-upgrade path: between
// install.Detect (flock free, dead RestartSec window) and this call, the
// unit can respawn and be seconds into a resume. SIGKILL runs no handlers
// — the crash-only architecture (flag + kernel flock release, aside-rename
// backups, atomic tars, transactional row writes) makes it safe by design;
// rune absorbed ~10k watchdog SIGABRTs over 18 days with zero data loss
// precisely because nothing rolled back.
//
// Sequence (race-free under mask; TIMING-BOUNDED if mask fails — see the
// invariant below):
//  1. capture is-enabled (BEFORE mask — a masked unit reports "masked").
//  2. mask --runtime: a masked unit cannot start, so Restart=always cannot
//     respawn between our kill and stop. Runtime-scoped: self-clears on
//     reboot, so a crashed takeover can never leave the box permanently
//     unable to run its upgrader.
//  3. kill --signal=SIGKILL: whole-cgroup kill (KillMode default), no
//     handlers run, kernel releases the flock on fd teardown.
//  4. poll MainPID==0 (≤10s): verify actually dead before touching state.
//  5. stop: nothing is alive to signal — this only cancels any pending
//     auto-restart job and lands the unit administratively inactive.
//  6. reset-failed: clears the failure state + NRestarts counter.
//  7. unmask: the unit is startable again — but nothing starts it until
//     the returned closure (or the operator) does.
//
// TIMING-BOUNDED invariant for the mask-FAILED fallback (not structural —
// STATBUS-039 review): without the mask, a respawn fires RestartSec after
// the kill, and the trailing stop would SIGTERM it. Safety then rests on
// RestartSec (30s, ops/statbus-upgrader.service) exceeding the kill→poll→
// stop window (≤10s) — the pending respawn never fires before stop cancels
// it. Anyone shortening RestartSec below ~10s voids this bound. Defense in
// depth only: the correctness serializer against a concurrent destructive
// restore is the recoveryRollback flock gate (finding 3), which holds
// regardless of mask/stop/timing.
//
// Why this exists separately from restartUpgradeService: restart() is
// is-active-gated and would no-op after our quiesce. We need an
// unconditional explicit start, conditional only on the captured
// is-enabled state. Operators who deliberately disabled the unit see no
// surprise resurrection; operators who simply had it running get their
// loop replaced by a single clean start at the end.
//
// All errors are logged + swallowed — recovery itself is the load-bearing
// path; systemd plumbing is best-effort observability around it.
func stopRestartUpgradeUnit(projDir, instance string, flockHeldByCaller bool) func() {
	wasEnabled := exec.Command("systemctl", "--user", "is-enabled", "--quiet", instance).Run() == nil

	// Diagnostic WHO for the audit log. Holder is DIAGNOSTIC ONLY — liveness is
	// decided by the flock, never by a stored PID (STATBUS-111 removed the PID).
	who := instance
	if flag, ferr := upgrade.ReadFlagFile(projDir); ferr == nil && flag != nil {
		who = fmt.Sprintf("%s (holder=%s, started=%s)", instance, flag.Holder, flag.StartedAt.Format(time.RFC3339))
	}
	fmt.Printf("Crash recovery: quiescing upgrader unit %s SIGKILL-class (was-enabled=%v) before reconciliation — never SIGTERM (TERM triggers the in-flight upgrade's rollback handler).\n", who, wasEnabled)
	if err := exec.Command("systemctl", "--user", "mask", "--runtime", instance).Run(); err != nil {
		fmt.Printf("Warning: systemctl --user mask --runtime %s failed: %v (proceeding — quiesce is then TIMING-BOUNDED: safe while RestartSec(30s) > kill→stop window(≤10s); the recoveryRollback flock gate covers correctness regardless)\n", instance, err)
	}
	if err := exec.Command("systemctl", "--user", "kill", "--signal=SIGKILL", instance).Run(); err != nil {
		// Factual: the kill command returned non-zero. This does NOT establish
		// liveness — kill can fail on a unit-name miss / dbus error, or because
		// the unit was already inactive. Death is confirmed via the flock below,
		// not from this exit status.
		fmt.Printf("Note: systemctl --user kill -s SIGKILL %s returned: %v (liveness confirmed below via the flock, not this exit status)\n", instance, err)
	}
	// Confirm the holder is actually gone via the AUTHORITATIVE signal: the
	// kernel flock on the upgrade flag file (IsFlockHeld). The kernel releases it
	// the instant the killed holder's fd is torn down, so a free flock means no
	// live upgrade — the same signal Detect (state.go) and recoveryRollback
	// (service.go) key on. Race-free and PID-reuse-immune, unlike a pidAlive/proc
	// check (which the service's post-swap PID survival makes unreliable —
	// service.go:784-789). OBSERVER, not gate: if the flock is still held at the
	// deadline we narrate loudly and PROCEED — recoveryRollback's flock gate is
	// the single authoritative serializer and yields rather than risk a
	// concurrent destructive restore, so correctness holds either way (and
	// halting here would force operator investigation, against the
	// unattended-self-heal goal).
	if flockHeldByCaller {
		fmt.Println("Crash recovery: this process owns the adopted upgrade lock; the unit's flock is not liveness evidence. Unit stopped.")
	} else if confirmUpgradeDeathViaFlock(projDir, flockConfirmTimeout, false) {
		fmt.Printf("Crash recovery: confirmed dead — upgrade flock on %s released; proceeding with takeover.\n", instance)
	} else {
		fmt.Printf("WARNING: upgrade flock STILL HELD %s after SIGKILL of %s — the upgrade holder may still be alive (%s). Proceeding anyway: recoveryRollback's flock gate is the authoritative serializer and will yield rather than risk a concurrent destructive restore; if recovery then yields, investigate the surviving process.\n", flockConfirmTimeout, instance, who)
	}
	if err := exec.Command("systemctl", "--user", "stop", instance).Run(); err != nil {
		// Nothing alive to signal — stop here only cancels a pending
		// auto-restart job and lands the unit inactive.
		fmt.Printf("Warning: systemctl --user stop %s failed: %v (recovery proceeding)\n", instance, err)
	}
	if err := exec.Command("systemctl", "--user", "reset-failed", instance).Run(); err != nil {
		// reset-failed is a hygiene call; failure is harmless.
		fmt.Printf("Note: systemctl --user reset-failed %s: %v\n", instance, err)
	}
	if err := exec.Command("systemctl", "--user", "unmask", "--runtime", instance).Run(); err != nil {
		fmt.Printf("Warning: systemctl --user unmask --runtime %s failed: %v (a reboot clears the runtime mask)\n", instance, err)
	}
	if !wasEnabled {
		return func() {
			fmt.Printf("Crash recovery: upgrader unit %s was not enabled at entry — leaving it stopped.\n", instance)
		}
	}
	return func() {
		fmt.Printf("Crash recovery: restarting upgrader unit %s (explicit start; restartUpgradeService is is-active-gated and would no-op here).\n", instance)
		// The shared start primitive (upgrader.go): clears a stale failed
		// state first so a start-rate-limited unit can recover.
		if err := submitUpgraderAction(instance, "start", false); err != nil {
			fmt.Printf("Warning: starting the upgrader failed: %v (recovery succeeded; start it with ./sb upgrader start)\n", err)
		}
	}
}

// flockConfirmTimeout bounds how long the quiesce waits for the SIGKILL'd
// upgrade holder's kernel flock to be released (matches the prior MainPID-poll
// budget). flockConfirmPollInterval is the poll cadence.
const (
	flockConfirmTimeout      = 10 * time.Second
	flockConfirmPollInterval = 500 * time.Millisecond
)

// confirmUpgradeDeathViaFlock polls the AUTHORITATIVE upgrade flock until it is
// released or `timeout` elapses. Returns true iff the flock was observed FREE
// within the window — the killed holder's fd torn down by the kernel ⇒ no live
// upgrade. This is the same signal Detect (upgrade.IsFlockHeld) and
// recoveryRollback (acquireFlock) key on: race-free and PID-reuse-immune (a
// recycled PID cannot inherit a dead holder's flock), unlike a pidAlive/proc
// check — which the service's post-swap PID survival makes unreliable
// (service.go:784-789). Extracted as a pure helper (no systemd) so it is
// unit-testable with a real Flock fixture.
func confirmUpgradeDeathViaFlock(projDir string, timeout time.Duration, flockHeldByCaller bool) bool {
	if flockHeldByCaller {
		return true
	}
	deadline := time.Now().Add(timeout)
	for {
		if !upgrade.IsFlockHeld(projDir) {
			return true // flock free → holder gone → confirmed dead
		}
		if !time.Now().Before(deadline) {
			return false // still held at deadline → caller narrates (observer)
		}
		time.Sleep(flockConfirmPollInterval)
	}
}

// upgradeUnitCrashLooping reports whether the upgrader unit is in a crash
// loop: NRestarts at or beyond the threshold. A healthy upgrade restarts
// the unit ONCE by design (the exit-42 binary-swap handoff; Restart=always
// catches it) and perhaps once more on a planned resume — three or more
// restarts means the unit is cycling, not progressing (rune sat at
// NRestarts=10229). Used by the StateLiveUpgrade takeover arm: a genuinely
// progressing upgrade (low restart count, flock held) keeps today's
// refusal; a crash-looping one is taken over.
//
// Conservative on any probe failure: returns false → the refusal path.
func upgradeUnitCrashLooping(projDir string) (string, bool) {
	if runtime.GOOS != "linux" {
		return "", false
	}
	instance := resolveUpgraderInstance()
	if instance == "" {
		return "", false
	}
	out, err := exec.Command("systemctl", "--user", "show", instance, "-p", "NRestarts", "--value").Output()
	if err != nil {
		return instance, false
	}
	n, err := strconv.Atoi(strings.TrimSpace(string(out)))
	if err != nil {
		return instance, false
	}
	const crashLoopThreshold = 3
	if n >= crashLoopThreshold {
		fmt.Printf("Upgrader unit %s is crash-looping (NRestarts=%d ≥ %d) — taking over recovery instead of refusing.\n",
			instance, n, crashLoopThreshold)
		return instance, true
	}
	return instance, false
}

// probeScheduledUpgradeUpstream reports whether a scheduled upgrade could
// download its ./sb and images right now (upgrade.ProbeUpstream). Tests
// replace it.
var probeScheduledUpgradeUpstream = func() error {
	return upgrade.ProbeUpstream(context.Background(), upgrade.UpstreamReleaseHost, upgrade.UpstreamImageHost)
}
