package cmd

import (
	"errors"
	"fmt"
	"math"
	"os"
	"strconv"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
)

var (
	migrateDescription string
	migrateExtension   string
	migrateTo          int64
	migrateUpTarget    string
	migrateUpNow       bool
	migrateDownTarget  string
	migrateRedoTarget  string
	migrateRedoConfirm bool
)

var migrateCmd = &cobra.Command{
	Use:     "migrate",
	Short:   "Manage database migrations",
	GroupID: developmentGroupID,
}

var migrateUpCmd = &cobra.Command{
	Use:   "up",
	Short: "Apply pending migrations",
	Long: `Apply pending migrations to the target database.

The --target flag selects which database to migrate:
  --target dev   (default) — POSTGRES_APP_DB (the working dev/runtime DB)
  --target seed             — POSTGRES_SEED_DB (the canonical fresh-from-
                              migrations DB; build-time only, never
                              worker-active); CI dumps it into the
                              published statbus-seed image.

The --target flag overrides POSTGRES_APP_DB + PGDATABASE in the process
env for this invocation; existing in-process callers (install, upgrade)
that don't pass --target keep targeting POSTGRES_APP_DB exactly as
before.`,
	RunE: func(cmd *cobra.Command, args []string) error {
		return runMigrateUp(migrateTo, true, cmd.Flags().Changed("target"))
	},
}

var migrateUpOneCmd = &cobra.Command{
	Use:   "one",
	Short: "Apply only one pending migration",
	RunE: func(cmd *cobra.Command, args []string) error {
		return runMigrateUp(migrateTo, false, cmd.Flags().Changed("target"))
	},
}

// runMigrateUp resolves --target to a database name, overrides
// POSTGRES_APP_DB + PGDATABASE in the process env (reverted on
// defer so subsequent in-process commands aren't affected), and
// invokes migrate.Up. The env override is the same shape Redo uses
// and matches the existing dev.sh:998 pattern.
func runMigrateUp(migrateTo int64, all bool, targetExplicit bool) error {
	projDir := config.ProjectDir()
	dbName, err := migrate.ResolveTargetDB(projDir, migrateUpTarget)
	if err != nil {
		return err
	}

	// STATBUS-150: an explicit --target (targetExplicit == cmd.Flags().Changed
	// ("target")) wins over an inherited-but-divergent PGDATABASE/POSTGRES_APP_DB
	// with one loud line; the default-target case still refuses per 146.
	restore, err := migrate.OverrideTargetDB(dbName, migrateUpTarget, targetExplicit)
	if err != nil {
		return err
	}
	defer restore()

	// --now: migrate without waiting for the worker's running task. Stop the worker container
	// as the upgrade does, end its sessions on the target database (a stopped client's backend
	// keeps running its SQL), migrate, start it again; the interrupted task reruns at its start.
	var stoppedForNow []string
	if migrateUpNow {
		stoppedForNow, err = migrate.StopWorkerForMigrate(projDir)
		if err != nil {
			_ = migrate.StartWorkerAfterMigrate(projDir, stoppedForNow)
			return err
		}
	}

	err = migrate.Up(projDir, migrateTo, all, verbose)
	// Before the exit-code boundary below, whose os.Exit skips deferred calls: the worker starts
	// again whether or not the migrations succeeded, as after an upgrade's stop.
	if migrateUpNow {
		if startErr := migrate.StartWorkerAfterMigrate(projDir, stoppedForNow); startErr != nil {
			fmt.Fprintf(os.Stderr, "Error: start the worker again: %v\n", startErr)
			if err == nil {
				err = startErr
			}
		}
	}

	// STATBUS-046 slice 2 (architect Q5) — explicit process-exit-code
	// boundary. Cobra maps a non-nil RunE error to exit 1 by default (see
	// cli/main.go), which would collapse a deterministic migration-SQL
	// failure into the same UNCLASSIFIED bucket as every other error. The
	// upgrade-recovery consumer (recovery_escalation.go's StepMigrateUp
	// classifier) reads ONLY the numeric exit code — never stderr text — so
	// a migrate.ExitDeterministic failure must terminate the process with
	// that code here, before returning through cobra's normal path.
	// os.Exit skips the deferred env-var restore above; that's fine, the
	// process is terminating. Mirrors cobra's own "Error: %v" stderr
	// format for operator-facing parity.
	if exitCode := migrate.ClassifyUpErr(err); exitCode == migrate.ExitDeterministic || exitCode == migrate.ExitResource {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(exitCode)
	}

	// STATBUS-156: a distinct, separate exit-code boundary from the check
	// above — ErrStaleRestoredMigration is a dev-tooling-only signal (see its
	// doc comment), unrelated to the STATBUS-046 A/B/C contract. `./dev.sh
	// recreate-seed`'s catch-up checks this exit code (never stderr text) to
	// auto-fall-back to FULL_REPLAY instead of surfacing a false immutability
	// refusal.
	var stale *migrate.ErrStaleRestoredMigration
	if errors.As(err, &stale) {
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(migrate.ExitStaleRestoredMigration)
	}

	return err
}

var migrateDownCmd = &cobra.Command{
	Use:   "down",
	Short: "Roll back the last migration",
	Long: `Roll back the most recently applied migration on the target database.

The --target flag selects which database to roll back, with exactly the
semantics ` + "`./sb migrate up`" + ` uses:
  --target dev   (default) — POSTGRES_APP_DB (the working dev/runtime DB)
  --target seed             — POSTGRES_SEED_DB (the canonical fresh-from-
                              migrations DB)

STATBUS-327: before this flag existed, down could ONLY reach dev. Reverting a
work-in-progress migration from the seed meant a full ` + "`./dev.sh recreate-seed`" + `
replay — minutes for what is now a two-second revert. Worse, the asymmetry
invited the hand-edit escape: deleting the ledger row or running the down SQL
by hand against the seed. The ledger is trustworthy precisely because nothing
edits it by hand, so a missing flag must never be the reason someone reaches
for that.

SCOPE IS UNCHANGED BY THE TARGET. This rolls back the LATEST applied migration
only; --to widens it to a range and ` + "`down all`" + ` to everything, exactly as
before. Those are deliberate wideners, and they widen identically on either
database — --target changes WHICH database is addressed, never HOW MUCH is
rolled back.`,
	RunE: func(cmd *cobra.Command, args []string) error {
		return runMigrateDown(migrateTo, false, cmd.Flags().Changed("target"))
	},
}

var migrateDownAllCmd = &cobra.Command{
	Use:   "all",
	Short: "Roll back all migrations",
	RunE: func(cmd *cobra.Command, args []string) error {
		return runMigrateDown(migrateTo, true, cmd.Flags().Changed("target"))
	},
}

// runMigrateDown is runMigrateUp's mirror: it resolves --target to a database
// name, overrides POSTGRES_APP_DB + PGDATABASE in the process env for this
// invocation (restored on defer so later in-process commands are unaffected),
// and invokes migrate.Down.
//
// Deliberately the SAME machinery, not a parallel implementation. ResolveTargetDB
// and OverrideTargetDB already carry the divergence refusal (STATBUS-146) and the
// explicit-target-wins rule (STATBUS-150); a second targeting path would have to
// re-earn both, and would drift from up the first time either changed.
//
// DEFAULT IS DEV, matching up rather than redo. Redo defaults to seed because it
// is a build-time repair verb; down is the developer's ordinary retreat from a
// WIP migration on the database they are working against. Changing that default
// would silently redirect every existing `./sb migrate down` in muscle memory,
// scripts and runbooks to a different database — a far worse hazard than the
// asymmetry this fixes.
func runMigrateDown(migrateTo int64, all bool, targetExplicit bool) error {
	projDir := config.ProjectDir()
	dbName, err := migrate.ResolveTargetDB(projDir, migrateDownTarget)
	if err != nil {
		return err
	}

	restore, err := migrate.OverrideTargetDB(dbName, migrateDownTarget, targetExplicit)
	if err != nil {
		return err
	}
	defer restore()

	return migrate.Down(projDir, migrateTo, all, verbose)
}

var migrateNewCmd = &cobra.Command{
	Use:   "new",
	Short: "Create a new migration file pair",
	RunE: func(cmd *cobra.Command, args []string) error {
		return migrate.New(config.ProjectDir(), migrateDescription, migrateExtension)
	},
}

var migrateRedoCmd = &cobra.Command{
	Use:   "redo <version>",
	Short: "Re-run a migration's down + up cycle and re-stamp content_hash",
	Long: `Re-run the migration's down.sql + up.sql for <version>, deleting
the tracking row in between, and re-inserting (so content_hash refreshes).

Use case: an already-applied migration's up.sql was edited (WIP), and the
next ` + "`./sb migrate up`" + ` errored with a content_hash mismatch and pointed
at this command. Redo recovers the schema without going through manual psql.

Constraints (enforced):
  --target {dev,seed}  default 'seed' (build-time DB; safe, disposable).
                       'dev' requires --confirm — destructive on a dev DB
                       with custom data because down.sql may drop tables.
  --target seed        requires POSTGRES_SEED_DB configured. The seed DB
                       is introduced in commit 3 of the seed feature; until
                       then this branch errors with guidance.
  Restricted to LATEST applied version. Intermediate redos leave
  dependent migrations' effects orphaned over a reverted base.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		version, err := strconv.ParseInt(args[0], 10, 64)
		if err != nil {
			return fmt.Errorf("invalid version %q: must be a 14-digit YYYYMMDDHHMMSS timestamp", args[0])
		}
		return migrate.Redo(config.ProjectDir(), version, migrateRedoTarget, migrateRedoConfirm, cmd.Flags().Changed("target"), verbose)
	},
}

var migrateFingerprintCmd = &cobra.Command{
	Use:   "fingerprint",
	Short: "Print the content fingerprint over all on-disk migrations",
	Long: `Print a stable sha256 fingerprint over the ORDERED set of every
up-migration file (*.up.sql and *.up.psql), each contributing its version and
content hash — the whole-set fingerprint (no --to bound). Read-only, no
database connection.

STATBUS-126: this reuses the SAME lister STATBUS-138's fingerprint machinery
already relies on (listMigrationFiles, fingerprint.go:29 — version-sorted,
version-unique, both .up.sql AND .up.psql, invalid strays skipped loudly). A
shell-local hash (e.g. cat migrations/*.up.sql | sha256sum) would recreate the
138 two-readers class at the fingerprint level: it would miss .up.psql files,
silently count invalid strays as content, and drift the moment the lister's
own rules change without this verb changing too. One definition, one lister.

Also useful standalone as a seed-pinning debug tool: compare two commits' or
two environments' fingerprints to confirm their migration sets are byte-
identical, without diffing the whole migrations/ directory by hand.`,
	RunE: func(cmd *cobra.Command, args []string) error {
		fp, err := migrate.UpMigrationsFingerprintUpTo(config.ProjectDir(), math.MaxInt64)
		if err != nil {
			return err
		}
		fmt.Println(fp)
		return nil
	},
}

func init() {
	migrateUpCmd.Flags().Int64Var(&migrateTo, "to", 0, "migrate up to this version (inclusive)")
	migrateUpCmd.Flags().StringVar(&migrateUpTarget, "target", "dev", "target DB: 'dev' (POSTGRES_APP_DB) or 'seed' (POSTGRES_SEED_DB)")
	migrateUpCmd.Flags().BoolVar(&migrateUpNow, "now", false, "do not wait for the worker's running task: stop the worker, end its database sessions, migrate, start it again (the task reruns)")
	migrateUpOneCmd.Flags().StringVar(&migrateUpTarget, "target", "dev", "target DB: 'dev' (POSTGRES_APP_DB) or 'seed' (POSTGRES_SEED_DB)")
	// STATBUS-327: down gains up's targeting. Registered on BOTH down and
	// `down all` — a flag on the parent alone would leave `down all` silently
	// dev-only, which is the same asymmetry this ticket exists to remove.
	migrateDownCmd.Flags().StringVar(&migrateDownTarget, "target", "dev", "target DB: 'dev' (POSTGRES_APP_DB) or 'seed' (POSTGRES_SEED_DB)")
	migrateDownAllCmd.Flags().StringVar(&migrateDownTarget, "target", "dev", "target DB: 'dev' (POSTGRES_APP_DB) or 'seed' (POSTGRES_SEED_DB)")
	migrateUpCmd.AddCommand(migrateUpOneCmd)

	migrateDownCmd.Flags().Int64Var(&migrateTo, "to", 0, "roll back to this version (inclusive)")
	migrateDownCmd.AddCommand(migrateDownAllCmd)

	migrateNewCmd.Flags().StringVarP(&migrateDescription, "description", "d", "", "migration description (required)")
	migrateNewCmd.Flags().StringVarP(&migrateExtension, "extension", "e", "sql", "file extension (sql or psql)")

	migrateRedoCmd.Flags().StringVar(&migrateRedoTarget, "target", "seed", "target DB: 'dev' (POSTGRES_APP_DB) or 'seed' (POSTGRES_SEED_DB)")
	migrateRedoCmd.Flags().BoolVar(&migrateRedoConfirm, "confirm", false, "required for --target dev (down.sql may be destructive on a dev DB with custom data)")

	migrateCmd.AddCommand(migrateUpCmd)
	migrateCmd.AddCommand(migrateDownCmd)
	migrateCmd.AddCommand(migrateNewCmd)
	migrateCmd.AddCommand(migrateRedoCmd)
	migrateCmd.AddCommand(migrateFingerprintCmd)
	rootCmd.AddCommand(migrateCmd)
}
