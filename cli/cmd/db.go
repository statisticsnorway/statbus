package cmd

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/compose"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/dbdump"
	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/fleet"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// runPgRestoreAtomic executes a pg_restore command and fails loudly on
// any error signal: non-zero exit code OR "pg_restore: error:" lines in
// stderr.
//
// The stderr scan is defense-in-depth against a regression that reverts
// --single-transaction. Without --single-transaction, pg_restore can
// exit 0 after some restore steps errored — the kind of silent half-
// success that tonight's tcc near-miss almost surfaced (forensics:
// tmp/install-state-machine-forensics.md). With --single-transaction
// in effect at every audited call site, any error already causes a
// non-zero exit; the scan catches the regression where that flag is
// removed or pg_restore changes its exit-code semantics in some edge
// case.
//
// The wrapper still streams stderr to os.Stderr so the operator sees
// the diagnostic in real time; the in-memory copy is used only for
// the post-run scan.
//
// Caller configures: cmd.Dir, cmd.Stdin (if needed). cmd.Stdout is
// set to os.Stdout if unset. cmd.Stderr MUST NOT be set by the
// caller — this helper wraps it; the runtime check fails loud if it
// is.
//
// label names the restore phase ("seed restore", "phase 1 pre-data",
// etc.) so the returned error reads as the operator's phase rather
// than a bare "pg_restore failed".
func runPgRestoreAtomic(cmd *exec.Cmd, label string) error {
	if cmd.Stderr != nil {
		return fmt.Errorf("runPgRestoreAtomic(%s): caller must not set cmd.Stderr (this helper wraps it)", label)
	}
	if cmd.Stdout == nil {
		cmd.Stdout = os.Stdout
	}
	var stderrBuf bytes.Buffer
	cmd.Stderr = io.MultiWriter(os.Stderr, &stderrBuf)

	runErr := cmd.Run()
	captured := stderrBuf.String()

	if strings.Contains(captured, "pg_restore: error:") {
		if runErr != nil {
			return fmt.Errorf("%s: pg_restore reported errors (transaction rolled back; database unchanged): %w", label, runErr)
		}
		return fmt.Errorf("%s: pg_restore reported errors in stderr despite exit 0 — regression signal (--single-transaction may have been reverted, or pg_restore changed its exit-code semantics)", label)
	}
	if runErr != nil {
		return fmt.Errorf("%s: pg_restore failed: %w", label, runErr)
	}
	return nil
}

var (
	restoreTo  string
	restoreYes bool
	backupKeep int

	validIdentifier = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9_]*$`)
)

// validateIdentifier checks that a database name or slot code contains only safe characters.
func validateIdentifier(name, label string) error {
	if !validIdentifier.MatchString(name) {
		return fmt.Errorf("%s %q contains invalid characters (only letters, digits, and underscores allowed)", label, name)
	}
	return nil
}

// ── helpers ──────────────────────────────────────────────────────────────────

// dbIsRunning checks whether the database container is healthy.
func dbIsRunning(projDir string) bool {
	cmd, err := composeCommand(projDir, "exec", "-T", "db",
		"pg_isready", "-U", "postgres")
	if err != nil {
		return false
	}
	return cmd.Run() == nil
}

// loadSlotCode reads DEPLOYMENT_SLOT_CODE from .env.config.
func loadSlotCode(projDir string) (string, error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env.config"))
	if err != nil {
		return "", fmt.Errorf("load .env.config: %w", err)
	}
	code, ok := f.Get("DEPLOYMENT_SLOT_CODE")
	if !ok || code == "" {
		return "", fmt.Errorf("DEPLOYMENT_SLOT_CODE not set in .env.config")
	}
	return code, nil
}

// loadDbName reads POSTGRES_APP_DB from .env.
func loadDbName(projDir string) (string, error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", fmt.Errorf("load .env: %w", err)
	}
	db, ok := f.Get("POSTGRES_APP_DB")
	if !ok || db == "" {
		return "", fmt.Errorf("POSTGRES_APP_DB not set in .env")
	}
	return db, nil
}

// loadSeedDbName reads POSTGRES_SEED_DB from .env. The seed DB is the
// canonical fresh-from-migrations baseline (build-time only; never
// worker-active), dumped by `./sb db seed dump` into the statbus-seed image.
func loadSeedDbName(projDir string) (string, error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", fmt.Errorf("load .env: %w", err)
	}
	db, ok := f.Get("POSTGRES_SEED_DB")
	if !ok || db == "" {
		return "", fmt.Errorf("POSTGRES_SEED_DB not set in .env. " +
			"Regenerate config to materialise it: `./sb config generate`")
	}
	return db, nil
}

// dumpTimestamp returns a filename-safe timestamp: YYYYMMDD_HHMMSS.
func dumpTimestamp() string {
	return time.Now().Format("20060102_150405")
}

// ensureDumpsDir creates the dbdumps/ directory if it does not exist.
func ensureDumpsDir(projDir string) (string, error) {
	dir := filepath.Join(projDir, "dbdumps")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return "", fmt.Errorf("create dbdumps directory: %w", err)
	}
	return dir, nil
}

// warnIfManyDumps prints a warning when 3+ dump files exist.
func warnIfManyDumps(dir string) {
	entries, err := filepath.Glob(filepath.Join(dir, "*.pg_dump"))
	if err != nil {
		return
	}
	if len(entries) >= 3 {
		fmt.Fprintf(os.Stderr, "Warning: %d dump files in %s — consider running 'sb db backup purge'\n", len(entries), dir)
	}
}

// humanSize formats bytes as a human-readable string.
func humanSize(bytes int64) string {
	const (
		kb = 1024
		mb = 1024 * kb
		gb = 1024 * mb
	)
	switch {
	case bytes >= gb:
		return fmt.Sprintf("%.1f GB", float64(bytes)/float64(gb))
	case bytes >= mb:
		return fmt.Sprintf("%.1f MB", float64(bytes)/float64(mb))
	case bytes >= kb:
		return fmt.Sprintf("%.1f KB", float64(bytes)/float64(kb))
	default:
		return fmt.Sprintf("%d B", bytes)
	}
}

// confirmAction reads y/n from /dev/tty. Returns true for yes.
func confirmAction(prompt string) bool {
	fmt.Fprintf(os.Stderr, "%s [y/N] ", prompt)
	tty, err := os.Open("/dev/tty")
	if err != nil {
		// If we can't open tty, read from stdin as fallback
		scanner := bufio.NewScanner(os.Stdin)
		if scanner.Scan() {
			answer := strings.TrimSpace(strings.ToLower(scanner.Text()))
			return answer == "y" || answer == "yes"
		}
		return false
	}
	defer func() { _ = tty.Close() }()
	scanner := bufio.NewScanner(tty)
	if scanner.Scan() {
		answer := strings.TrimSpace(strings.ToLower(scanner.Text()))
		return answer == "y" || answer == "yes"
	}
	return false
}

// ── db status ────────────────────────────────────────────────────────────────

var dbCmd = &cobra.Command{
	Use:     "db",
	Short:   "Database operations (backup, restore, snapshot, status)",
	GroupID: operationsGroupID,
}

var dbStatusCmd = &cobra.Command{
	Use:   "status",
	Short: "Check if the database is running",
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		if dbIsRunning(projDir) {
			fmt.Println("Database is running")
			return nil
		}
		return fmt.Errorf("database is not running")
	},
}

// ── db backup ────────────────────────────────────────────────────────────────

// backupCmd groups the database backups: the portable pg_dump files in
// <checkout>/dbdumps that the upgrader writes on BACKUP_INTERVAL, that an
// uninstall keeps, and that ./sb db restore loads (STATBUS-574). The raw
// volume copies the upgrader takes before each upgrade are the upgrade
// snapshots under ./sb db snapshot instead.
var backupCmd = &cobra.Command{
	Use:   "backup",
	Short: "Manage database backups (pg_dump files in dbdumps/)",
}

var dbDumpCmd = &cobra.Command{
	Use:   "create",
	Short: "Back up the local database to dbdumps/",
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()

		if !dbIsRunning(projDir) {
			return fmt.Errorf("database is not running — start it with 'sb start all'")
		}

		fmt.Println("Dumping database ...")

		// dbdump.DumpDatabase is the shared, atomic (.tmp→rename) core, also used
		// by the upgrader's scheduled backup (STATBUS-113).
		outPath, err := dbdump.DumpDatabase(projDir)
		if err != nil {
			return err
		}

		info, err := os.Stat(outPath)
		if err != nil {
			return err
		}
		fmt.Printf("Done: %s (%s)\n", outPath, humanSize(info.Size()))

		// STATBUS-456: the upgrade/install logs travel WITH the dump — a
		// restored copy must be able to show the logs its rows reference.
		// Archived AFTER pg_dump succeeds, so the archive can only be newer
		// than the rows. A companion failure never fails the dump itself.
		if err := writeLogsCompanionForLocalDump(projDir, outPath); err != nil {
			fmt.Fprintf(os.Stderr, "Warning: could not write log companion archive: %v\n", err)
		}

		warnIfManyDumps(dbdump.DumpsDir(projDir))
		return nil
	},
}

// writeLogsCompanionForLocalDump archives maintenance/logs/ and tmp/upgrade-logs/ (minus symlinks)
// plus the tmp/install-logs/ files the database references into
// <stem>.logs.tar.zst (gzip fallback) beside the dump.
func writeLogsCompanionForLocalDump(projDir, dumpPath string) error {
	refs, err := dbdump.ReferencedInstallLogs(projDir)
	if err != nil {
		return err
	}
	companion, count, err := dbdump.WriteLogsCompanion(projDir, dumpPath, refs)
	if err != nil {
		return err
	}
	info, err := os.Stat(companion)
	if err != nil {
		return err
	}
	if count == 0 {
		fmt.Printf("Logs:  %s (empty — no upgrade/install logs found) (%s)\n", companion, humanSize(info.Size()))
	} else {
		fmt.Printf("Logs:  %s (%d files, %s)\n", companion, count, humanSize(info.Size()))
	}
	return nil
}

// ── db download ──────────────────────────────────────────────────────────────

var dbDownloadCmd = &cobra.Command{
	Use:   "download <code>",
	Short: "Download a database dump from a remote server",
	Long: `Download a database dump from a remote StatBus deployment via SSH.

The code corresponds to the deployment slot (e.g., "no", "dev", "demo").
Resolves the slot's box from the fleet registry in cloud.sh, so a multi-tenant
slot and a standalone host both work, and streams a pg_dump.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		code := args[0]
		slot, err := resolveFleetSlot(projDir, code)
		if err != nil {
			return err
		}
		sshUser, sshHost, err := slot.SSHUserHost()
		if err != nil {
			return err
		}
		remoteDB := slot.Database()

		// Check SSH connectivity
		fmt.Printf("Checking SSH connectivity to %s@%s ...\n", sshUser, sshHost)
		sshCheck := exec.Command("ssh",
			"-o", "ConnectTimeout=10",
			"-o", "BatchMode=yes",
			slot.SSHTarget,
			"echo ok")
		if out, err := sshCheck.CombinedOutput(); err != nil {
			return fmt.Errorf("SSH connection failed: %w\n%s", err, string(out))
		}

		dumpsDir, err := ensureDumpsDir(projDir)
		if err != nil {
			return err
		}

		filename := fmt.Sprintf("%s_%s.pg_dump", code, dumpTimestamp())
		outPath := filepath.Join(dumpsDir, filename)

		fmt.Printf("Downloading %s from %s@%s ...\n", remoteDB, sshUser, sshHost)

		sshCmd := exec.Command("ssh",
			slot.SSHTarget,
			fmt.Sprintf("cd %s && docker compose exec -T db pg_dump -Fc --no-owner --exclude-table-data=auth.secrets -U postgres %s", fleet.RemoteWorkdir, remoteDB))

		outFile, err := os.Create(outPath)
		if err != nil {
			return fmt.Errorf("create output file: %w", err)
		}
		defer func() { _ = outFile.Close() }()

		sshCmd.Stdout = outFile
		sshCmd.Stderr = os.Stderr

		if err := sshCmd.Run(); err != nil {
			_ = os.Remove(outPath) // best-effort cleanup of the partial dump
			return fmt.Errorf("remote pg_dump failed: %w", err)
		}

		info, err := os.Stat(outPath)
		if err != nil {
			return err
		}
		if info.Size() == 0 {
			_ = os.Remove(outPath) // best-effort cleanup of the empty dump
			return fmt.Errorf("download produced an empty file — check remote database")
		}

		fmt.Printf("Done: %s (%s)\n", outPath, humanSize(info.Size()))

		// STATBUS-456: fetch the log companion too, streamed straight off the
		// box (no remote temp file). A failed/empty stream leaves NO companion
		// file and never fails the download.
		downloadLogsCompanion(projDir, outPath, slot)

		warnIfManyDumps(dumpsDir)
		return nil
	},
}

// resolveFleetSlot maps a slot code to the box that hosts it. cloud.sh's
// FLEET_REGISTRY is the one table that knows both the multi-tenant niue slots
// and the standalone boxes (STATBUS-562: `no` moved to rune, so synthesizing
// statbus_no@niue reached a user that no longer exists). The code also names
// the remote database, so it must remain a plain identifier.
func resolveFleetSlot(projDir, code string) (fleet.Slot, error) {
	if err := validateIdentifier(code, "slot code"); err != nil {
		return fleet.Slot{}, err
	}
	registry, err := fleet.Load(projDir)
	if err != nil {
		return fleet.Slot{}, err
	}
	return registry.Lookup(code)
}

// downloadLogsCompanion streams the remote maintenance/logs/ (tmp/logs/ on a box
// still on an earlier release) and tmp/upgrade-logs/ (regular files
// only — the `latest` symlink never crosses) plus the tmp/install-logs/ files
// the remote database references into <stem>.logs.tar.gz beside the dump. The
// remote side produces the tar stream; nothing is staged on the box. A
// zero-byte or failed stream is cleaned up and reported, not fatal.
func downloadLogsCompanion(projDir, dumpPath string, slot fleet.Slot) {
	companionPath := dbdump.LogsCompanionPathFor(dumpPath, false) // remote streams gzip
	fmt.Println("Downloading log companion ...")

	// Resolve the referenced install-logs set on the box (it has psql via
	// docker compose), normalize both stored shapes ("install-logs/<name>"
	// and bare basename) to member paths rooted at the project dir, and
	// stream one tar.gz. find -type f skips the `latest` symlink.
	// --ignore-failed-read: a reference whose file is already gone degrades
	// to a warning, not a failed stream.
	// The SQL is double-quoted here; it contains single quotes but no $, "
	// or backticks. The script goes over stdin (bash -s), so no outer
	// quoting layer is needed.
	remoteDB := slot.Database()
	remoteScript := fmt.Sprintf(`cd %[1]s
{ find maintenance/logs tmp/logs tmp/upgrade-logs -mindepth 1 -type f 2>/dev/null
  docker compose exec -T db psql -U postgres -d %[2]s -At -c "%[3]s" \
    | tr -d '\r' \
    | sed -e 's#^tmp/install-logs/##' -e 's#^install-logs/##' \
    | grep -E '^[A-Za-z0-9._-]+$' \
    | sed -e 's#^#tmp/install-logs/#'
} | sort -u | tar -czf - --ignore-failed-read --files-from -
`,
		fleet.RemoteWorkdir, remoteDB, strings.TrimSpace(dbdump.ReferencedInstallLogsSQL))

	sshCmd := exec.Command("ssh",
		slot.SSHTarget,
		"bash", "-s")

	outFile, err := os.Create(companionPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Warning: could not create log companion file: %v\n", err)
		return
	}
	defer func() { _ = outFile.Close() }()

	sshCmd.Stdin = strings.NewReader(remoteScript)
	sshCmd.Stdout = outFile
	sshCmd.Stderr = os.Stderr
	if err := sshCmd.Run(); err != nil {
		_ = os.Remove(companionPath) // never leave a bogus companion
		fmt.Fprintf(os.Stderr, "Warning: log companion stream failed (logs not included): %v\n", err)
		return
	}
	info, err := os.Stat(companionPath)
	if err != nil || info.Size() == 0 {
		_ = os.Remove(companionPath) // a zero-byte stream is not a companion
		fmt.Println("Logs:  remote stream produced nothing — no log companion written")
		return
	}
	fmt.Printf("Logs:  %s (%s)\n", companionPath, humanSize(info.Size()))
}

// ── db backup list ───────────────────────────────────────────────────────────

var dumpsListCmd = &cobra.Command{
	Use:   "list",
	Short: "List database backups in dbdumps/",
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		dumpsDir := filepath.Join(projDir, "dbdumps")

		entries, err := filepath.Glob(filepath.Join(dumpsDir, "*.pg_dump"))
		if err != nil {
			return err
		}
		if len(entries) == 0 {
			fmt.Println("No dump files found in dbdumps/")
			return nil
		}

		sort.Strings(entries)
		for _, path := range entries {
			info, err := os.Stat(path)
			if err != nil {
				continue
			}
			// The log companion (STATBUS-456) travels with the dump; show
			// whether this dump carries one.
			logs := "(no logs)"
			if companion := dbdump.FindLogsCompanion(path); companion != "" {
				if cinfo, err := os.Stat(companion); err == nil {
					logs = fmt.Sprintf("+ logs %s", humanSize(cinfo.Size()))
				}
			}
			fmt.Printf("  %-50s %10s  %s\n", filepath.Base(path), humanSize(info.Size()), logs)
		}
		fmt.Printf("\n%d dump file(s)\n", len(entries))
		return nil
	},
}

// ── db backup purge ──────────────────────────────────────────────────────────

var dumpsPurgeCmd = &cobra.Command{
	Use:   "purge [keep_count]",
	Short: "Delete old database backups, keeping newest N per source (default: 1)",
	Args:  cobra.MaximumNArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()

		keepCount := 1
		if len(args) > 0 {
			n, err := strconv.Atoi(args[0])
			if err != nil || n < 0 {
				return fmt.Errorf("keep_count must be a non-negative integer")
			}
			keepCount = n
		}

		// dbdump.DumpsToPurge is the shared retention core (keep newest N per
		// source prefix); the cobra command previews + confirms, then deletes
		// via dbdump.PurgeDumps. The service (STATBUS-113) calls PurgeDumps headless.
		toDelete, err := dbdump.DumpsToPurge(projDir, keepCount)
		if err != nil {
			return err
		}
		if len(toDelete) == 0 {
			fmt.Println("Nothing to purge")
			return nil
		}

		fmt.Println("The following files will be deleted:")
		for _, p := range toDelete {
			info, _ := os.Stat(p)
			size := "?"
			if info != nil {
				size = humanSize(info.Size())
			}
			fmt.Printf("  %-50s %s\n", filepath.Base(p), size)
		}

		if !confirmAction(fmt.Sprintf("Delete %d file(s)?", len(toDelete))) {
			fmt.Println("Aborted")
			return nil
		}

		deleted, err := dbdump.PurgeDumps(projDir, keepCount)
		for _, p := range deleted {
			fmt.Printf("  Deleted %s\n", filepath.Base(p))
		}
		if err != nil {
			return err
		}
		fmt.Printf("Purged %d file(s)\n", len(deleted))
		return nil
	},
}

// ── db restore ───────────────────────────────────────────────────────────────

// restoreSQL contains the 4-phase restore logic shared between local and remote modes.

const deferCheckConstraintsSQL = `
CREATE TABLE public._deferred_checks AS
SELECT n.nspname AS schema_name, c.relname AS table_name,
    con.conname AS constraint_name,
    pg_get_constraintdef(con.oid) AS constraint_def
FROM pg_constraint con
JOIN pg_class c ON con.conrelid = c.oid
JOIN pg_namespace n ON c.relnamespace = n.oid
WHERE con.contype = 'c'
  AND pg_get_constraintdef(con.oid) ~ '\m[a-z_]+\.[a-z_]+\(';
DO $$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT * FROM public._deferred_checks
    LOOP
        RAISE NOTICE 'Deferring: %.%.%', r.schema_name, r.table_name, r.constraint_name;
        EXECUTE format('ALTER TABLE %I.%I DROP CONSTRAINT %I', r.schema_name, r.table_name, r.constraint_name);
    END LOOP;
END $$;
`

const reAddCheckConstraintsSQL = `
DO $$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT * FROM public._deferred_checks
    LOOP
        RAISE NOTICE 'Re-adding: %.%.%', r.schema_name, r.table_name, r.constraint_name;
        EXECUTE format('ALTER TABLE %I.%I ADD CONSTRAINT %I %s', r.schema_name, r.table_name, r.constraint_name, r.constraint_def);
    END LOOP;
END $$;
DROP TABLE public._deferred_checks;
`

// materializeUserRolesSQL replicates the role-creation block of
// auth.sync_user_credentials_and_roles() — see
// migrations/20260129150046_add_email_normalization_trigger.up.sql:78-95.
//
// The trigger fires per row on live INSERT/UPDATE of auth.user, but pg_dump
// places it in post-data, so it is not yet installed when COPY auth.user
// runs during pg_restore. After Phase 2.5 loads auth.user data via plain
// COPY, this block walks the table and materialises the cluster-level
// roles + memberships the trigger would have created. Cluster passwords
// are NOT set here — they aren't in the dump (encrypted_password lives in
// auth.user; the cluster-level password is only set when NEW.password is
// passed in plaintext, which restore can't provide).
const materializeUserRolesSQL = `
DO $$
DECLARE u RECORD;
BEGIN
    FOR u IN SELECT email, statbus_role::text AS sb_role FROM auth.user LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = u.email) THEN
            EXECUTE format('CREATE ROLE %I LOGIN INHERIT', u.email);
            EXECUTE format('GRANT authenticated TO %I', u.email);
            EXECUTE format('GRANT %I TO authenticator', u.email);
            EXECUTE format('GRANT %I TO %I', u.sb_role, u.email);
        END IF;
    END LOOP;
END $$;
`

var dbRestoreCmd = &cobra.Command{
	Use:   "restore <file>",
	Short: "Restore a database dump (locally or to a remote server)",
	Long: `Restore a pg_dump file to a StatBus database.

By default restores to the local database. Use --to <code> to restore
to a remote deployment (e.g., --to dev, --to no).

The restore uses a 4-phase process to handle cross-schema CHECK constraints:
  1. Pre-data (schema only)
  2. Save and drop cross-schema CHECK constraints
  3. Data + post-data (indexes, triggers, etc.)
  4. Re-add the saved CHECK constraints`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		dumpFile := args[0]

		// Resolve bare filename against dbdumps/
		if !filepath.IsAbs(dumpFile) && !strings.Contains(dumpFile, string(os.PathSeparator)) {
			candidate := filepath.Join(projDir, "dbdumps", dumpFile)
			if _, err := os.Stat(candidate); err == nil {
				dumpFile = candidate
			}
		}
		// Also resolve relative paths
		if !filepath.IsAbs(dumpFile) {
			abs, err := filepath.Abs(dumpFile)
			if err == nil {
				dumpFile = abs
			}
		}

		if _, err := os.Stat(dumpFile); err != nil {
			return fmt.Errorf("dump file not found: %s", dumpFile)
		}

		if restoreTo != "" {
			return restoreRemote(projDir, dumpFile, restoreTo)
		}
		return restoreLocal(projDir, dumpFile)
	},
}

func restoreLocal(projDir string, dumpFile string) (result error) {
	dbName, err := loadDbName(projDir)
	if err != nil {
		return err
	}
	if err := validateIdentifier(dbName, "database name"); err != nil {
		return err
	}

	if !dbIsRunning(projDir) {
		return fmt.Errorf("database is not running — start it with 'sb start all'")
	}

	fmt.Printf("Restore %s to local database %s\n", filepath.Base(dumpFile), dbName)
	if !restoreYes && !confirmAction("This will DROP and recreate the database. Continue?") {
		fmt.Println("Aborted")
		return nil
	}
	guard, err := upgrade.AcquireOperatorStartGuard(projDir, "operator:db-restore")
	if err != nil {
		return err
	}
	defer func() { result = errors.Join(result, guard.Release()) }()

	// Stop worker and rest
	fmt.Println("Stopping worker and rest ...")
	stopServices, buildErr := composeCommand(projDir, "stop", "worker", "rest")
	if buildErr != nil {
		return fmt.Errorf("construct service stop: %w", buildErr)
	}
	stopServices.Stdout = os.Stdout
	stopServices.Stderr = os.Stderr
	if err := stopServices.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "Warning: could not stop services: %v\n", err)
	}

	// Terminate connections and drop/create database
	fmt.Println("Dropping and recreating database ...")
	terminateSQL := fmt.Sprintf(`
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = '%s' AND pid <> pg_backend_pid();
`, strings.ReplaceAll(dbName, "'", "''"))
	// pgx.Identifier.Sanitize returns the value already wrapped in
	// double quotes with internal " doubled and NULs stripped — the
	// canonical "always use the library's identifier quoting" path.
	// validIdentifier already rejects malformed names upstream, so this
	// is belt-and-suspenders, but uniform for any identifier
	// interpolation in this codebase.
	qDbName := pgx.Identifier{dbName}.Sanitize()
	dropSQL := fmt.Sprintf(`DROP DATABASE IF EXISTS %s;`, qDbName)
	createSQL := fmt.Sprintf(`CREATE DATABASE %s;`, qDbName)

	terminateCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"psql", "-U", "postgres", "-c", terminateSQL)
	if buildErr != nil {
		return fmt.Errorf("construct connection termination: %w", buildErr)
	}
	terminateCmd.Stdout = os.Stdout
	terminateCmd.Stderr = os.Stderr
	_ = terminateCmd.Run() // Ignore error — no connections is fine

	// Use separate -c flags: DROP/CREATE DATABASE cannot run inside a transaction,
	// and a single -c with multiple statements is wrapped in a transaction by psql.
	dropCreateCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"psql", "-U", "postgres", "-c", dropSQL, "-c", createSQL)
	if buildErr != nil {
		return fmt.Errorf("construct database recreation: %w", buildErr)
	}
	dropCreateCmd.Stdout = os.Stdout
	dropCreateCmd.Stderr = os.Stderr
	if err := dropCreateCmd.Run(); err != nil {
		return fmt.Errorf("drop/create database failed: %w", err)
	}

	// Copy dump into container once and build TOC lists that reorder ACLs to
	// run AFTER data + post-data. pg_dump files per-relation ACLs in pre-data
	// adjacent to their CREATE TABLE; running them there fails when they
	// reference end-user roles whose names are emails — those roles only
	// exist on production because the auth.user BEFORE INSERT trigger
	// sync_user_credentials_and_roles_trigger creates them on signup. The
	// trigger itself is in post-data (pg_dump default for triggers), so it's
	// NOT installed when auth.user data loads in pg_restore — replaying the
	// trigger pathway via --section=data alone won't work.
	//
	// Pipeline:
	//   Phase 1   pre-data, --no-acl                (schema, no GRANTs)
	//   Phase 2   defer cross-schema CHECKs         (psql)
	//   Phase 2.5 auth.user data ONLY               (pg_restore -L)
	//   Phase 2.6 materialize PG roles per row      (psql, replicates trigger)
	//   Phase 3   data (minus auth.user) + post-data + ACLs in one transaction
	//   Phase 4   re-add CHECKs                     (psql)
	//
	// CREATE ROLE is transactional — Phase 2.6 inside its own psql call commits
	// the roles. Phase 3 runs in its own transaction; if it fails, data rolls
	// back but roles persist (cluster-level). On retry, Phase 2.6 is idempotent
	// (IF NOT EXISTS guard), so the second run is clean.
	fmt.Println("Copying dump into container and building TOC lists ...")
	cpCmd, buildErr := composeCommand(projDir, "cp", dumpFile, "db:/tmp/restore.pg_dump")
	if buildErr != nil {
		return fmt.Errorf("construct dump copy: %w", buildErr)
	}
	cpCmd.Stdout = os.Stdout
	cpCmd.Stderr = os.Stderr
	if err := cpCmd.Run(); err != nil {
		return fmt.Errorf("copy dump into container: %w", err)
	}
	defer func() {
		rm, buildErr := composeCommand(projDir, "exec", "-T", "db",
			"rm", "-f",
			"/tmp/restore.pg_dump",
			"/tmp/restore-data.list",
			"/tmp/restore-data-other.list",
			"/tmp/restore-auth-user.list",
			"/tmp/restore-post.list",
			"/tmp/restore-acl.list",
			"/tmp/restore-phase3.list")
		if buildErr != nil {
			return
		}
		_ = rm.Run() // best-effort temp-file cleanup inside the container
	}()

	buildList, buildErr := composeCommand(projDir, "exec", "-T", "db", "sh", "-c",
		`set -e
pg_restore -l --section=data      /tmp/restore.pg_dump | grep -E '^[0-9]+;'        > /tmp/restore-data.list
pg_restore -l --section=post-data /tmp/restore.pg_dump | grep -E '^[0-9]+;'        > /tmp/restore-post.list
pg_restore -l --section=pre-data  /tmp/restore.pg_dump | grep -E '^[0-9]+;.* ACL ' > /tmp/restore-acl.list

# Split auth.user TABLE DATA out so we can load it BEFORE materializing roles.
# Triggers on auth.user are in post-data and don't exist at data-load time, so
# the role-creation trigger pathway is unavailable; the restore tool replays
# the trigger's role logic in Phase 2.6 against the just-loaded data.
grep    ' TABLE DATA auth user ' /tmp/restore-data.list > /tmp/restore-auth-user.list
grep -v ' TABLE DATA auth user ' /tmp/restore-data.list > /tmp/restore-data-other.list

cat /tmp/restore-data-other.list /tmp/restore-post.list /tmp/restore-acl.list > /tmp/restore-phase3.list`)
	if buildErr != nil {
		return fmt.Errorf("construct TOC list builder: %w", buildErr)
	}
	buildList.Stdout = os.Stdout
	buildList.Stderr = os.Stderr
	if err := buildList.Run(); err != nil {
		return fmt.Errorf("build TOC list: %w", err)
	}

	// Phase 0: sql_saga at the dump's own version (see preinstallDumpSqlSaga).
	sqlSagaVersion, err := preinstallDumpSqlSaga(projDir, dbName)
	if err != nil {
		return err
	}
	fmt.Printf("Phase 0: sql_saga created at the dump's version %s\n", sqlSagaVersion)

	// Phase 1: pre-data WITHOUT ACLs (deferred to Phase 3).
	fmt.Println("Phase 1: Restoring schema (pre-data, no ACLs) ...")
	phase1, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"pg_restore", "-U", "postgres", "-d", dbName,
		"--no-owner", "--no-acl", "--single-transaction",
		"--section=pre-data",
		"/tmp/restore.pg_dump")
	if buildErr != nil {
		return fmt.Errorf("construct phase 1 restore: %w", buildErr)
	}
	if err := runPgRestoreAtomic(phase1, "phase 1 (pre-data)"); err != nil {
		return err
	}

	// Phase 2: save and drop cross-schema CHECK constraints
	fmt.Println("Phase 2: Deferring cross-schema CHECK constraints ...")
	deferCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"psql", "-U", "postgres", "-d", dbName, "-c", deferCheckConstraintsSQL)
	if buildErr != nil {
		return fmt.Errorf("construct phase 2 constraint deferral: %w", buildErr)
	}
	deferCmd.Stdout = os.Stdout
	deferCmd.Stderr = os.Stderr
	if err := deferCmd.Run(); err != nil {
		return fmt.Errorf("phase 2 (defer constraints) failed: %w", err)
	}

	// Phase 2.5: Load auth.user data in isolation. Triggers don't exist yet
	// (created in post-data), so no side effects from BEFORE/AFTER triggers
	// fire during this targeted COPY.
	fmt.Println("Phase 2.5: Loading auth.user data ...")
	phase25, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"pg_restore", "-U", "postgres", "-d", dbName,
		"--no-owner", "--single-transaction",
		"-L", "/tmp/restore-auth-user.list",
		"/tmp/restore.pg_dump")
	if buildErr != nil {
		return fmt.Errorf("construct phase 2.5 restore: %w", buildErr)
	}
	if err := runPgRestoreAtomic(phase25, "phase 2.5 (auth.user data)"); err != nil {
		return err
	}

	// Phase 2.6: Materialize PG roles from auth.user. Replicates the
	// role-creation block of auth.sync_user_credentials_and_roles() (see
	// migrations/20260129150046_add_email_normalization_trigger.up.sql:78-95).
	// Idempotent (IF NOT EXISTS guard) so re-runs after a Phase 3 failure are
	// safe. Drift risk is low — the trigger's role block changes rarely.
	fmt.Println("Phase 2.6: Materializing PG roles from auth.user ...")
	materializeCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"psql", "-U", "postgres", "-d", dbName,
		"-v", "ON_ERROR_STOP=1",
		"-c", materializeUserRolesSQL)
	if buildErr != nil {
		return fmt.Errorf("construct phase 2.6 role materialization: %w", buildErr)
	}
	materializeCmd.Stdout = os.Stdout
	materializeCmd.Stderr = os.Stderr
	if err := materializeCmd.Run(); err != nil {
		return fmt.Errorf("phase 2.6 (materialize roles) failed: %w", err)
	}

	// Phase 3: remaining data + post-data + ACLs in one transaction. ACLs run
	// last in the TOC list order, after every grantee role has been created.
	fmt.Println("Phase 3: Restoring remaining data + post-data + ACLs (single transaction) ...")
	phase3, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"pg_restore", "-U", "postgres", "-d", dbName,
		"--no-owner", "--single-transaction",
		"-L", "/tmp/restore-phase3.list",
		"/tmp/restore.pg_dump")
	if buildErr != nil {
		return fmt.Errorf("construct phase 3 restore: %w", buildErr)
	}
	if err := runPgRestoreAtomic(phase3, "phase 3 (data + post-data + ACLs)"); err != nil {
		return err
	}

	// Phase 4: re-add CHECK constraints
	fmt.Println("Phase 4: Re-adding cross-schema CHECK constraints ...")
	reAddCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
		"psql", "-U", "postgres", "-d", dbName, "-c", reAddCheckConstraintsSQL)
	if buildErr != nil {
		return fmt.Errorf("construct phase 4 constraint restore: %w", buildErr)
	}
	reAddCmd.Stdout = os.Stdout
	reAddCmd.Stderr = os.Stderr
	if err := reAddCmd.Run(); err != nil {
		return fmt.Errorf("phase 4 (re-add constraints) failed: %w", err)
	}

	// Phase 5: extensions to the image default, after data and ACLs (Phase 3).
	fmt.Println("Phase 5: Extension lifecycle step ...")
	if err := reconcileRestoredExtensions(projDir); err != nil {
		return err
	}

	// Reload JWT secret from credentials
	fmt.Println("Reloading JWT secret ...")
	credsFile, err := dotenv.Load(filepath.Join(projDir, ".env.credentials"))
	if err == nil {
		if jwtSecret, ok := credsFile.Get("JWT_SECRET"); ok && jwtSecret != "" {
			jwtSQL := fmt.Sprintf(`
DO $$ BEGIN
  IF EXISTS (SELECT FROM pg_tables WHERE schemaname = 'auth' AND tablename = 'secrets') THEN
    UPDATE auth.secrets SET value = '%s' WHERE key = 'jwt_secret';
  END IF;
END $$;
`, strings.ReplaceAll(jwtSecret, "'", "''"))
			jwtCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
				"psql", "-U", "postgres", "-d", dbName, "-c", jwtSQL)
			if buildErr != nil {
				return fmt.Errorf("construct JWT secret reload: %w", buildErr)
			}
			jwtCmd.Stdout = os.Stdout
			jwtCmd.Stderr = os.Stderr
			// STATBUS-185: hard-fail. The restored dump carries ITS OWN
			// jwt_secret; this reload rewrites it to match .env.credentials.
			// If it fails silently the DB serves with the wrong secret and
			// EVERY authentication fails token verification — an auth outage
			// with no other signal. The DB is already in a wrong state, so
			// proceeding is the corruption path: refuse loudly with a remedy.
			if err := jwtCmd.Run(); err != nil {
				return fmt.Errorf("failed to reload the JWT secret into auth.secrets after restore: %w\n"+
					"The database would serve with the dump's stale jwt_secret — every authentication would fail token verification, with no other signal. "+
					"Fix the DB connection (check `docker compose exec -T db psql`), then re-run the restore (the reload is idempotent)", err)
			}
		}
	}

	// Set deployment_slot_code as a per-database GUC. Consumed by
	// auth/...:1312 via current_setting('app.settings.deployment_slot_code',
	// true). Public.settings was never a (key,value) table — that shape was
	// fabricated by an earlier port; see migrations/0010_create_table_settings.up.sql
	// for the real columnar schema.
	slotCode, err := loadSlotCode(projDir)
	if err == nil {
		if err := validateIdentifier(slotCode, "slot code"); err != nil {
			return err
		}
		// validateIdentifier guarantees [a-zA-Z][a-zA-Z0-9_]*, so single-quote
		// wrapping is safe; qDbName is already sanitized as an identifier.
		slotSQL := fmt.Sprintf(`ALTER DATABASE %s SET app.settings.deployment_slot_code TO '%s';`,
			qDbName, slotCode)
		slotCmd, buildErr := composeCommand(projDir, "exec", "-T", "db",
			"psql", "-U", "postgres", "-c", slotSQL)
		if buildErr != nil {
			return fmt.Errorf("construct deployment slot update: %w", buildErr)
		}
		slotCmd.Stdout = os.Stdout
		slotCmd.Stderr = os.Stderr
		if err := slotCmd.Run(); err != nil {
			return fmt.Errorf("set deployment_slot_code failed: %w", err)
		}
	}

	// Re-apply local .users.yml so the operator can sign in again. Restore
	// replaces auth.user with the source deployment's rows; the bcrypt
	// hashes in encrypted_password are theirs (and cluster role passwords
	// aren't in the dump at all). Upserting via public.user_create() fires
	// the auth.user trigger, which resets encrypted_password to bcrypt of
	// the .users.yml password and runs ALTER ROLE %I WITH PASSWORD %L on
	// the cluster role. Skipped silently if .users.yml is absent.
	if _, err := os.Stat(filepath.Join(projDir, ".users.yml")); err == nil {
		fmt.Println("Re-applying .users.yml so local sign-in works ...")
		if err := applyUsersYML(projDir); err != nil {
			return fmt.Errorf("apply .users.yml: %w", err)
		}
	}

	// STATBUS-316: the restore, as a whole, is done here — every data-
	// mutating phase (1, 2.5, 3, 4, .users.yml) has run. Normalize now, once,
	// not after any individual phase above (a sequence's owning table isn't
	// necessarily fully loaded until Phase 3 completes).
	fmt.Println("Normalizing sequences to match restored data ...")
	if err := normalizeAllSequences(projDir, dbName); err != nil {
		return fmt.Errorf("normalize sequences: %w", err)
	}

	// Restart worker and rest
	fmt.Println("Restarting worker and rest ...")
	startServices, buildErr := composeCommand(projDir, "start", "worker", "rest")
	if buildErr != nil {
		return fmt.Errorf("construct service restart: %w", buildErr)
	}
	startServices.Stdout = os.Stdout
	startServices.Stderr = os.Stderr
	if err := startServices.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "Warning: could not restart services: %v\n", err)
	}

	// STATBUS-456: unpack the log companion (if the dump carries one) into
	// tmp/, merging with what is already on disk. This NEVER fails the
	// database restore — the database is already restored at this point and
	// the logs are supplementary evidence.
	fmt.Println("Restoring log companion ...")
	found, logCount, logErr := dbdump.RestoreLogsCompanion(projDir, dumpFile)
	switch {
	case logErr != nil:
		fmt.Fprintf(os.Stderr, "Warning: could not unpack log companion: %v\n", logErr)
	case !found:
		fmt.Println("Logs:  no companion archive beside this dump — logs were not included in this dump")
	default:
		fmt.Printf("Logs:  restored %d file(s) into %s (merged with existing)\n", logCount, filepath.Join(projDir, "tmp"))
	}

	fmt.Println("Restore complete")
	return nil
}

func restoreRemote(projDir string, dumpFile string, code string) error {
	slot, err := resolveFleetSlot(projDir, code)
	if err != nil {
		return err
	}
	sshUser, sshHost, err := slot.SSHUserHost()
	if err != nil {
		return err
	}
	remoteDB := slot.Database()

	fmt.Printf("Restore %s to remote %s (%s@%s)\n", filepath.Base(dumpFile), remoteDB, sshUser, sshHost)
	if !restoreYes && !confirmAction("This will DROP and recreate the REMOTE database. Continue?") {
		fmt.Println("Aborted")
		return nil
	}

	// Check SSH connectivity
	fmt.Printf("Checking SSH connectivity to %s@%s ...\n", sshUser, sshHost)
	sshCheck := exec.Command("ssh",
		"-o", "ConnectTimeout=10",
		"-o", "BatchMode=yes",
		fmt.Sprintf("%s@%s", sshUser, sshHost),
		"echo ok")
	if out, err := sshCheck.CombinedOutput(); err != nil {
		return fmt.Errorf("SSH connection failed: %w\n%s", err, string(out))
	}

	// Upload dump file via scp
	remotePath := fmt.Sprintf("%s/dbdumps/%s", fleet.RemoteWorkdir, filepath.Base(dumpFile))
	fmt.Printf("Uploading %s ...\n", filepath.Base(dumpFile))

	// Ensure remote dbdumps/ directory exists
	mkdirCmd := exec.Command("ssh",
		slot.SSHTarget,
		fmt.Sprintf("mkdir -p %s/dbdumps", fleet.RemoteWorkdir))
	mkdirCmd.Stderr = os.Stderr
	if err := mkdirCmd.Run(); err != nil {
		return fmt.Errorf("create remote dbdumps directory: %w", err)
	}

	scpCmd := exec.Command("scp", dumpFile,
		fmt.Sprintf("%s:%s", slot.SSHTarget, remotePath))
	scpCmd.Stdout = os.Stdout
	scpCmd.Stderr = os.Stderr
	if err := scpCmd.Run(); err != nil {
		return fmt.Errorf("scp upload failed: %w", err)
	}

	// Build the remote restore script as a heredoc
	remoteScript := fmt.Sprintf(`set -e
cd %[7]s

echo "Stopping worker and rest ..."
docker compose stop worker rest || true

echo "Terminating connections and recreating database ..."
docker compose exec -T db psql -U postgres -c "
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = '%[1]s' AND pid <> pg_backend_pid();
" || true

docker compose exec -T db psql -U postgres \
    -c 'DROP DATABASE IF EXISTS %[4]s;' \
    -c 'CREATE DATABASE %[4]s;'

echo "Copying dump into container and building TOC lists ..."
docker compose cp dbdumps/%[2]s db:/tmp/restore.pg_dump
docker compose exec -T db sh -c '
set -e
pg_restore -l --section=data      /tmp/restore.pg_dump | grep -E "^[0-9]+;"        > /tmp/restore-data.list
pg_restore -l --section=post-data /tmp/restore.pg_dump | grep -E "^[0-9]+;"        > /tmp/restore-post.list
pg_restore -l --section=pre-data  /tmp/restore.pg_dump | grep -E "^[0-9]+;.* ACL " > /tmp/restore-acl.list
grep    " TABLE DATA auth user " /tmp/restore-data.list > /tmp/restore-auth-user.list
grep -v " TABLE DATA auth user " /tmp/restore-data.list > /tmp/restore-data-other.list
cat /tmp/restore-data-other.list /tmp/restore-post.list /tmp/restore-acl.list > /tmp/restore-phase3.list
'

echo "Phase 1: Restoring schema (pre-data, no ACLs) ..."
docker compose exec -T db pg_restore -U postgres -d %[1]s \
    --no-owner --no-acl --single-transaction \
    --section=pre-data /tmp/restore.pg_dump

echo "Phase 2: Deferring cross-schema CHECK constraints ..."
docker compose exec -T db psql -U postgres -d %[1]s -c "
CREATE TABLE public._deferred_checks AS
SELECT n.nspname AS schema_name, c.relname AS table_name,
    con.conname AS constraint_name,
    pg_get_constraintdef(con.oid) AS constraint_def
FROM pg_constraint con
JOIN pg_class c ON con.conrelid = c.oid
JOIN pg_namespace n ON c.relnamespace = n.oid
WHERE con.contype = 'c'
  AND pg_get_constraintdef(con.oid) ~ '\m[a-z_]+\.[a-z_]+\(';
DO \$\$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT * FROM public._deferred_checks
    LOOP
        RAISE NOTICE 'Deferring: %%.%%.%%', r.schema_name, r.table_name, r.constraint_name;
        EXECUTE format('ALTER TABLE %%I.%%I DROP CONSTRAINT %%I', r.schema_name, r.table_name, r.constraint_name);
    END LOOP;
END \$\$;
"

echo "Phase 2.5: Loading auth.user data ..."
docker compose exec -T db pg_restore -U postgres -d %[1]s \
    --no-owner --single-transaction \
    -L /tmp/restore-auth-user.list /tmp/restore.pg_dump

echo "Phase 2.6: Materializing PG roles from auth.user ..."
docker compose exec -T db psql -U postgres -d %[1]s -v ON_ERROR_STOP=1 -c "
DO \$\$
DECLARE u RECORD;
BEGIN
    FOR u IN SELECT email, statbus_role::text AS sb_role FROM auth.user LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = u.email) THEN
            EXECUTE format('CREATE ROLE %%I LOGIN INHERIT', u.email);
            EXECUTE format('GRANT authenticated TO %%I', u.email);
            EXECUTE format('GRANT %%I TO authenticator', u.email);
            EXECUTE format('GRANT %%I TO %%I', u.sb_role, u.email);
        END IF;
    END LOOP;
END \$\$;
"

echo "Phase 3: Restoring remaining data + post-data + ACLs (single transaction) ..."
docker compose exec -T db pg_restore -U postgres -d %[1]s \
    --no-owner --single-transaction \
    -L /tmp/restore-phase3.list /tmp/restore.pg_dump

echo "Phase 4: Re-adding cross-schema CHECK constraints ..."
docker compose exec -T db psql -U postgres -d %[1]s -c "
DO \$\$ DECLARE r RECORD;
BEGIN
    FOR r IN SELECT * FROM public._deferred_checks
    LOOP
        RAISE NOTICE 'Re-adding: %%.%%.%%', r.schema_name, r.table_name, r.constraint_name;
        EXECUTE format('ALTER TABLE %%I.%%I ADD CONSTRAINT %%I %%s', r.schema_name, r.table_name, r.constraint_name, r.constraint_def);
    END LOOP;
END \$\$;
DROP TABLE public._deferred_checks;
"

docker compose exec -T db rm -f \
    /tmp/restore.pg_dump \
    /tmp/restore-data.list /tmp/restore-data-other.list /tmp/restore-auth-user.list \
    /tmp/restore-post.list /tmp/restore-acl.list /tmp/restore-phase3.list

echo "Setting deployment_slot_code ..."
docker compose exec -T db psql -U postgres -c \
    "ALTER DATABASE %[4]s SET app.settings.deployment_slot_code TO '%[3]s';"

echo "Restarting worker and rest ..."
if ! ./sb start all_except_app; then
    echo "WARNING: services remain stopped; run: ssh %[5]s@%[6]s \"cd %[7]s && ./sb install\" for recovery diagnosis before retrying: ssh %[5]s@%[6]s \"cd %[7]s && ./sb start all_except_app\"" >&2
fi

echo "Cleaning up uploaded dump ..."
rm -f dbdumps/%[2]s

echo "Restore complete"
`, remoteDB, filepath.Base(dumpFile), code, pgx.Identifier{remoteDB}.Sanitize(), sshUser, sshHost, fleet.RemoteWorkdir)

	fmt.Println("Running remote restore ...")
	sshRestore := exec.Command("ssh",
		slot.SSHTarget,
		"bash", "-s")
	sshRestore.Stdin = strings.NewReader(remoteScript)
	sshRestore.Stdout = os.Stdout
	sshRestore.Stderr = os.Stderr
	if err := sshRestore.Run(); err != nil {
		return fmt.Errorf("remote restore failed: %w", err)
	}

	return nil
}

// ── db snapshot ──────────────────────────────────────────────────────────────

// loadVolumeName reads COMPOSE_INSTANCE_NAME from .env and derives the Docker volume name.
func loadVolumeName(projDir string) (string, error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", fmt.Errorf("load .env: %w", err)
	}
	name, ok := f.Get("COMPOSE_INSTANCE_NAME")
	if !ok || name == "" {
		return "", fmt.Errorf("COMPOSE_INSTANCE_NAME not set in .env")
	}
	return name + "-db-data", nil
}

// snapshotArchiveSuffix ends every archive ./sb db snapshot create writes.
// Archives are named <slot>_<YYYYMMDD_HHMMSS>.snapshot.tar.gz and live in
// <project>/dbdumps beside the logical dumps (<slot>_<ts>.pg_dump), so a
// snapshot stays with the installation it was taken from and its name says
// which slot that was (STATBUS-590). A raw volume copy only fits the
// installation it came from; list, restore and purge therefore act only on
// the archives of the current DEPLOYMENT_SLOT_CODE. The upgrader's own
// pre-upgrade snapshot is a different thing and stays in
// ~/statbus-upgrade-snapshots (upgrade.SnapshotRoot).
const snapshotArchiveSuffix = ".snapshot.tar.gz"

// snapshotArchiveSlot returns the slot code an archive name was taken from,
// or "" when the name is not a snapshot archive.
func snapshotArchiveSlot(name string) string {
	stem, ok := strings.CutSuffix(filepath.Base(name), snapshotArchiveSuffix)
	ts := len("20060102_150405") // dumpTimestamp's width
	if !ok || len(stem) <= ts+1 || stem[len(stem)-ts-1] != '_' {
		return ""
	}
	return stem[:len(stem)-ts-1]
}

// snapshotArchives returns this slot's snapshot archives in <project>/dbdumps,
// oldest first (the timestamp sorts lexically).
func snapshotArchives(projDir, slot string) ([]string, error) {
	entries, err := filepath.Glob(filepath.Join(dbdump.DumpsDir(projDir), "*"+snapshotArchiveSuffix))
	if err != nil {
		return nil, err
	}
	var own []string
	for _, path := range entries {
		if snapshotArchiveSlot(path) == slot {
			own = append(own, path)
		}
	}
	sort.Strings(own)
	return own, nil
}

// snapshotCreatePaths returns where ./sb db snapshot create writes its
// archive and stages the volume copy, both under <project>/dbdumps.
func snapshotCreatePaths(projDir, ts string) (archive, staging string, err error) {
	slot, err := loadSlotCode(projDir)
	if err != nil {
		return "", "", err
	}
	dir := dbdump.DumpsDir(projDir)
	return filepath.Join(dir, slot+"_"+ts+snapshotArchiveSuffix), filepath.Join(dir, "staging"), nil
}

// dockerComposeStop stops a docker compose profile (e.g., "all" or specific service).
func dockerComposeStop(projDir string, profileOrService string) error {
	var cmd *exec.Cmd
	var err error
	if profileOrService == "db" || profileOrService == "worker" || profileOrService == "rest" || profileOrService == "app" {
		cmd, err = composeCommand(projDir, "stop", profileOrService)
	} else {
		cmd, err = composeCommand(projDir, "--profile", profileOrService, "down", "--remove-orphans")
	}
	if err != nil {
		return err
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

// dockerComposeStart starts a docker compose profile.
func dockerComposeStart(projDir string, profileOrService string) (result error) {
	var guard *upgrade.OperatorStartGuard
	if profileOrService != "db" {
		var err error
		guard, err = upgrade.AcquireOperatorStartGuard(projDir, "operator:db-start")
		if err != nil {
			return err
		}
		defer func() { result = errors.Join(result, guard.Release()) }()
	}
	var cmd *exec.Cmd
	var err error
	if profileOrService == "db" || profileOrService == "worker" || profileOrService == "rest" || profileOrService == "app" {
		cmd, err = composeCommand(projDir, "start", profileOrService)
	} else {
		cmd, err = compose.Up(context.Background(), projDir, "--profile", profileOrService, "-d")
	}
	if err != nil {
		return err
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

var snapshotCmd = &cobra.Command{
	Use:   "snapshot",
	Short: "Manage upgrade snapshots (raw copies of the database volume)",
	Long: `Manage upgrade snapshots: raw copies of the PostgreSQL data folder in the
Docker volume, the kind the upgrader takes before each upgrade so it can roll
back. A snapshot only fits this installation. For a portable copy, use
./sb db backup instead.

Archives are stored in <project>/dbdumps/ as <slot>_<timestamp>.snapshot.tar.gz,
beside the backups. list, restore and purge act only on this slot's archives.

Subcommands:
  create    Create a new snapshot archive (stops db briefly)
  restore   Restore a snapshot archive to the Docker volume
  list      List snapshot archives
  purge     Delete old archives`,
}

var backupCreateCmd = &cobra.Command{
	Use:   "create",
	Short: "Create an upgrade snapshot archive of the database volume",
	Long: `Stop the database, rsync the Docker volume to a local directory,
restart the database, then archive to a tar.gz file.

The database will be briefly unavailable during the rsync.`,
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()

		volumeName, err := loadVolumeName(projDir)
		if err != nil {
			return err
		}

		archivePath, stagingDir, err := snapshotCreatePaths(projDir, dumpTimestamp())
		if err != nil {
			return err
		}
		bkDir := filepath.Dir(stagingDir)

		// Create staging directory
		if err := os.MkdirAll(stagingDir, 0755); err != nil {
			return fmt.Errorf("create staging directory: %w", err)
		}

		// Step 1: Stop the database for a consistent backup
		fmt.Println("Stopping database ...")
		if err := dockerComposeStop(projDir, "db"); err != nil {
			return fmt.Errorf("stop database: %w", err)
		}

		// Step 2: rsync from Docker volume to staging directory
		fmt.Printf("Copying volume %s to staging ...\n", volumeName)
		rsyncCmd, buildErr := compose.DockerCommandContext(context.Background(), projDir, "run", "--rm",
			"-v", volumeName+":/source:ro",
			"-v", stagingDir+":/backup",
			"alpine", "sh", "-c",
			"apk add --no-cache rsync >/dev/null 2>&1 && rsync -a --delete /source/ /backup/",
		)
		if buildErr != nil {
			return fmt.Errorf("construct snapshot rsync container: %w", buildErr)
		}
		rsyncCmd.Dir = projDir
		rsyncCmd.Stdout = os.Stdout
		rsyncCmd.Stderr = os.Stderr
		if err := rsyncCmd.Run(); err != nil {
			// Try to restart db even if rsync fails — best-effort: the
			// function already returns the rsync error below regardless.
			fmt.Println("Restarting database after rsync failure ...")
			_ = dockerComposeStart(projDir, "db")
			return fmt.Errorf("rsync from volume failed: %w", err)
		}

		// Step 3: Restart the database
		fmt.Println("Restarting database ...")
		if err := dockerComposeStart(projDir, "db"); err != nil {
			fmt.Fprintf(os.Stderr, "Warning: could not restart database: %v\n", err)
		}

		// Step 4: Archive to tar.gz
		fmt.Printf("Archiving to %s ...\n", filepath.Base(archivePath))
		tarCmd := exec.Command("tar", "-czf", archivePath,
			"-C", bkDir, "staging")
		tarCmd.Stdout = os.Stdout
		tarCmd.Stderr = os.Stderr
		if err := tarCmd.Run(); err != nil {
			return fmt.Errorf("tar archive failed: %w", err)
		}

		// Clean up staging directory
		_ = os.RemoveAll(stagingDir) // best-effort cleanup; a leftover staging dir is harmless

		info, err := os.Stat(archivePath)
		if err != nil {
			return err
		}

		fmt.Printf("Done: %s (%s)\n", archivePath, humanSize(info.Size()))
		return nil
	},
}

var backupRestoreCmd = &cobra.Command{
	Use:   "restore <name>",
	Short: "Restore an upgrade snapshot archive",
	Long: `Stop all services, extract the snapshot archive, rsync to the Docker volume,
then restart all services.

The name can be a full filename (ug_20261106_190000.snapshot.tar.gz),
the name without .snapshot.tar.gz, or just the timestamp. Only archives
taken from this installation's slot are accepted.`,
	Args: cobra.ExactArgs(1),
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		name := args[0]

		volumeName, err := loadVolumeName(projDir)
		if err != nil {
			return err
		}

		archivePath, err := resolveSnapshotArchive(projDir, name)
		if err != nil {
			return err
		}
		bkDir := dbdump.DumpsDir(projDir)

		fmt.Printf("Restore %s to volume %s\n", filepath.Base(archivePath), volumeName)
		if !confirmAction("This will REPLACE the database volume contents. Continue?") {
			fmt.Println("Aborted")
			return nil
		}

		stagingDir := filepath.Join(bkDir, "staging")

		// Clean staging first
		_ = os.RemoveAll(stagingDir) // best-effort cleanup; a leftover staging dir is harmless

		// Step 1: Extract archive to staging
		fmt.Printf("Extracting %s ...\n", filepath.Base(archivePath))
		tarCmd := exec.Command("tar", "-xzf", archivePath, "-C", bkDir)
		tarCmd.Stdout = os.Stdout
		tarCmd.Stderr = os.Stderr
		if err := tarCmd.Run(); err != nil {
			return fmt.Errorf("extract archive failed: %w", err)
		}

		// Step 2: Stop all services
		fmt.Println("Stopping all services ...")
		if err := dockerComposeStop(projDir, "all"); err != nil {
			fmt.Fprintf(os.Stderr, "Warning: could not stop all services: %v\n", err)
		}

		// Step 3: rsync from staging to Docker volume
		fmt.Printf("Restoring to volume %s ...\n", volumeName)
		rsyncCmd, buildErr := compose.DockerCommandContext(context.Background(), projDir, "run", "--rm",
			"-v", stagingDir+":/source:ro",
			"-v", volumeName+":/dest",
			"alpine", "sh", "-c",
			"apk add --no-cache rsync >/dev/null 2>&1 && rsync -a --delete /source/ /dest/",
		)
		if buildErr != nil {
			return fmt.Errorf("construct restore rsync container: %w", buildErr)
		}
		rsyncCmd.Dir = projDir
		rsyncCmd.Stdout = os.Stdout
		rsyncCmd.Stderr = os.Stderr
		if err := rsyncCmd.Run(); err != nil {
			return fmt.Errorf("rsync to volume failed: %w", err)
		}

		// Clean up staging
		_ = os.RemoveAll(stagingDir) // best-effort cleanup; a leftover staging dir is harmless

		// Step 4: Start all services
		fmt.Println("Starting all services ...")
		if err := dockerComposeStart(projDir, "all"); err != nil {
			return fmt.Errorf("start services: %w", err)
		}

		fmt.Println("Restore complete")
		return nil
	},
}

// resolveSnapshotArchive finds this slot's snapshot archive in
// <project>/dbdumps matching a user-provided name: the full filename (or its
// path), the name without .snapshot.tar.gz, or just the timestamp. An archive
// of another slot is refused, because a volume copy only fits the
// installation it was taken from.
func resolveSnapshotArchive(projDir, name string) (string, error) {
	slot, err := loadSlotCode(projDir)
	if err != nil {
		return "", err
	}
	base := strings.TrimSuffix(filepath.Base(name), snapshotArchiveSuffix)
	if other := snapshotArchiveSlot(base + snapshotArchiveSuffix); other != "" && other != slot {
		return "", fmt.Errorf("%s was taken from slot %s, and this installation is slot %s. A snapshot only fits the installation it came from; use ./sb db restore with a backup to move data between installations", base+snapshotArchiveSuffix, other, slot)
	}
	own, err := snapshotArchives(projDir, slot)
	if err != nil {
		return "", err
	}
	for _, path := range own {
		file := filepath.Base(path)
		if file == base+snapshotArchiveSuffix || file == slot+"_"+base+snapshotArchiveSuffix {
			return path, nil
		}
	}
	return "", fmt.Errorf("no snapshot archive of slot %s matches %s\nRun './sb db snapshot list' to see the archives", slot, name)
}

var backupListCmd = &cobra.Command{
	Use:   "list",
	Short: "List upgrade snapshot archives",
	RunE: func(cmd *cobra.Command, args []string) error {
		projDir := config.ProjectDir()
		slot, err := loadSlotCode(projDir)
		if err != nil {
			return err
		}
		bkDir := dbdump.DumpsDir(projDir)
		entries, err := snapshotArchives(projDir, slot)
		if err != nil {
			return err
		}
		if len(entries) == 0 {
			fmt.Printf("No snapshot archives of %s in %s\n", slot, bkDir)
			return nil
		}

		fmt.Printf("Snapshot archives of %s in %s:\n\n", slot, bkDir)
		for _, path := range entries {
			info, err := os.Stat(path)
			if err != nil {
				continue
			}
			fmt.Printf("  %-45s %8s  %s\n",
				filepath.Base(path),
				humanSize(info.Size()),
				info.ModTime().Format("2006-01-02 15:04:05"),
			)
		}
		fmt.Printf("\n%d archive(s)\n", len(entries))
		return nil
	},
}

var backupPurgeCmd = &cobra.Command{
	Use:   "purge",
	Short: "Delete old snapshot archives, keeping newest N (default 7)",
	RunE: func(cmd *cobra.Command, args []string) error {
		toDelete, err := snapshotPurgeSelection(config.ProjectDir(), backupKeep)
		if err != nil {
			return err
		}
		if len(toDelete) == 0 {
			fmt.Printf("Nothing to purge: this slot has at most %d snapshot archive(s) (--keep %d)\n", backupKeep, backupKeep)
			return nil
		}

		fmt.Println("The following archives will be deleted:")
		var totalSize int64
		for _, p := range toDelete {
			info, _ := os.Stat(p)
			size := "?"
			if info != nil {
				size = humanSize(info.Size())
				totalSize += info.Size()
			}
			fmt.Printf("  %-45s %s\n", filepath.Base(p), size)
		}
		fmt.Printf("\n%d archive(s), %s total\n", len(toDelete), humanSize(totalSize))

		if !confirmAction(fmt.Sprintf("Delete %d archive(s)?", len(toDelete))) {
			fmt.Println("Aborted")
			return nil
		}

		for _, p := range toDelete {
			if err := os.Remove(p); err != nil {
				fmt.Fprintf(os.Stderr, "Warning: could not remove %s: %v\n", filepath.Base(p), err)
			} else {
				fmt.Printf("  Deleted %s\n", filepath.Base(p))
			}
		}
		fmt.Printf("Purged %d archive(s)\n", len(toDelete))
		return nil
	},
}

// snapshotPurgeSelection returns this slot's snapshot archives beyond the
// newest keep, oldest first. Other slots' archives and the logical dumps in
// the same folder are never selected.
func snapshotPurgeSelection(projDir string, keep int) ([]string, error) {
	slot, err := loadSlotCode(projDir)
	if err != nil {
		return nil, err
	}
	own, err := snapshotArchives(projDir, slot)
	if err != nil || len(own) <= keep {
		return nil, err
	}
	return own[:len(own)-keep], nil
}

// ── init ─────────────────────────────────────────────────────────────────────

func init() {
	dbRestoreCmd.Flags().StringVar(&restoreTo, "to", "", "remote deployment slot code to restore to (e.g., dev, no, demo)")
	dbRestoreCmd.Flags().BoolVar(&restoreYes, "yes", false, "skip confirmation prompt")

	backupCmd.AddCommand(dbDumpCmd)
	backupCmd.AddCommand(dumpsListCmd)
	backupCmd.AddCommand(dumpsPurgeCmd)

	backupPurgeCmd.Flags().IntVar(&backupKeep, "keep", 7, "number of newest archives to keep")
	snapshotCmd.AddCommand(backupCreateCmd)
	snapshotCmd.AddCommand(backupRestoreCmd)
	snapshotCmd.AddCommand(backupListCmd)
	snapshotCmd.AddCommand(backupPurgeCmd)

	dbCmd.AddCommand(dbStatusCmd)
	dbCmd.AddCommand(backupCmd)
	dbCmd.AddCommand(dbDownloadCmd)
	dbCmd.AddCommand(dbRestoreCmd)
	dbCmd.AddCommand(snapshotCmd)

	rootCmd.AddCommand(dbCmd)
}
