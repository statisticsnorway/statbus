// Package migrate handles database schema migrations.
//
// Migrations live in migrations/ as pairs of YYYYMMDDHHMMSS_description.(up|down).(sql|psql).
// Applied migrations are tracked in db.migration table.
// Ported from Crystal cli/src/migrate.cr.
package migrate

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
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
	"github.com/statisticsnorway/statbus/cli/internal/compose"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/dbroute"
	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/inject"
	"github.com/statisticsnorway/statbus/cli/internal/testguard"
)

// CommandContext constructs database-tool commands returned by PsqlCommand,
// PgDumpCommand, and PgRestoreCommand. Docker compose mode must pass through the
// CLI-wide compose authority chokepoint; host-tool mode remains a direct exec.
func CommandContext(ctx context.Context, projDir, name string, args ...string) (*exec.Cmd, error) {
	if name == "docker" {
		return compose.DockerCommandContext(ctx, projDir, args...)
	}
	var cmd *exec.Cmd
	switch filepath.Base(name) {
	case "psql":
		cmd = exec.CommandContext(ctx, "psql", args...)
	case "pg_dump":
		cmd = exec.CommandContext(ctx, "pg_dump", args...)
	case "pg_restore":
		cmd = exec.CommandContext(ctx, "pg_restore", args...)
	default:
		return nil, fmt.Errorf("unsupported database-tool executable %q", name)
	}
	if err := testguard.Check(filepath.Base(name), cmd.Path); err != nil {
		return nil, err
	}
	cmd.Dir = projDir
	return cmd, nil
}

func Command(projDir, name string, args ...string) (*exec.Cmd, error) {
	return CommandContext(context.Background(), projDir, name, args...)
}

// MigrationFile represents a parsed migration filename.
type MigrationFile struct {
	Version     int64
	Path        string
	Description string
	IsUp        bool
	Extension   string // "sql" or "psql"
}

// filenameRegex parses: YYYYMMDDHHMMSS_description.(up|down).(sql|psql)
var filenameRegex = regexp.MustCompile(`^(\d{14})_([^0-9].+)\.(up|down)\.(sql|psql)$`)

// parseMigrationFile extracts version, description, direction, extension from a migration path.
func parseMigrationFile(path string) (*MigrationFile, error) {
	base := filepath.Base(path)
	m := filenameRegex.FindStringSubmatch(base)
	if m == nil {
		return nil, fmt.Errorf("invalid migration filename: %s (expected YYYYMMDDHHMMSS_description.(up|down).sql)", base)
	}

	version, err := strconv.ParseInt(m[1], 10, 64)
	if err != nil {
		return nil, fmt.Errorf("invalid version in %s: %w", base, err)
	}

	// Validate timestamp format
	if _, err := time.Parse("20060102150405", m[1]); err != nil {
		return nil, fmt.Errorf("invalid timestamp in %s: %w", base, err)
	}

	return &MigrationFile{
		Version:     version,
		Path:        path,
		Description: m[2],
		IsUp:        m[3] == "up",
		Extension:   m[4],
	}, nil
}

// ParseMigrationName parses a migrations/ file name the way the applier does:
// the version of a valid up migration (YYYYMMDDHHMMSS that is a real time,
// .up.sql or .up.psql), ok=false for a down file, err for a name the applier
// would skip (see listMigrationFiles). Every reader of migrations/ that does not
// go through listMigrationFiles, such as a git-tree listing, uses this so no
// reader counts a file the applier ignores.
func ParseMigrationName(base string) (version int64, ok bool, err error) {
	mf, err := parseMigrationFile(base)
	if err != nil {
		return 0, false, err
	}
	return mf.Version, mf.IsUp, nil
}

// InvalidMigrationFiles names every *.up.sql / *.up.psql in projDir/migrations
// that the applier would skip. It is the authoring-time refusal: the repo test
// TestRepoMigrationFilesAreValid, the pre-commit hook and the arc fixture
// builder fail on a non-empty result, so an invalid name never ships.
func InvalidMigrationFiles(projDir string) ([]string, error) {
	var bad []string
	for _, pat := range []string{"*.up.sql", "*.up.psql"} {
		matches, err := filepath.Glob(filepath.Join(projDir, "migrations", pat))
		if err != nil {
			return nil, err
		}
		for _, f := range matches {
			if _, err := parseMigrationFile(f); err != nil {
				bad = append(bad, err.Error())
			}
		}
	}
	sort.Strings(bad)
	return bad, nil
}

// useDockerPsql determines whether to use docker compose exec for psql.
// DOCKER_PSQL=1/true forces docker mode. DOCKER_PSQL=0/false forces host mode.
// Otherwise auto-detects: host psql if available, docker fallback if not.
func useDockerPsql() bool {
	if v := os.Getenv("DOCKER_PSQL"); v != "" {
		return v == "1" || v == "true"
	}
	_, err := exec.LookPath("psql")
	return err != nil // use docker if psql not on host
}

// PsqlCommand returns the command path, arg prefix, and environment for running psql.
// Auto-detects host psql vs docker compose exec, with DOCKER_PSQL env override.
func PsqlCommand(projDir string) (psqlPath string, prefixArgs []string, env []string, err error) {
	if useDockerPsql() {
		f, loadErr := dotenv.Load(filepath.Join(projDir, ".env"))
		if loadErr != nil {
			return "", nil, nil, fmt.Errorf("load .env for docker psql: %w", loadErr)
		}
		// Process env overrides .env file — allows PGDATABASE=... ./sb migrate up
		getOr := func(key, fallback string) string {
			if v := os.Getenv(key); v != "" {
				return v
			}
			if v, ok := f.Get(key); ok {
				return v
			}
			return fallback
		}
		user := getOr("POSTGRES_ADMIN_USER", "postgres")
		// PGDATABASE env (operator-standard) wins over POSTGRES_APP_DB (.env default).
		// Matches psql's own resolution: `-d <flag>` > PGDATABASE > defaults.
		// User-supplied `-d` in args appears AFTER this prefix's `-d` so psql's
		// last-wins behaviour preserves the explicit override.
		db := os.Getenv("PGDATABASE")
		if db == "" {
			db = getOr("POSTGRES_APP_DB", "statbus_local")
		}
		return "docker", []string{"compose", "exec", "-T", "-w", "/statbus", "db", "psql", "-U", user, "-d", db}, nil, nil
	}

	hostPath, err := exec.LookPath("psql")
	if err != nil {
		return "", nil, nil, fmt.Errorf("psql not found on host and docker fallback disabled: %w", err)
	}
	hostEnv, err := psqlEnv(projDir)
	if err != nil {
		return "", nil, nil, err
	}
	return hostPath, nil, hostEnv, nil
}

// PgDumpCommand returns the command path, arg prefix, and environment for
// running pg_dump — the pg_dump analogue of PsqlCommand. It exists so seed
// creation can run inside the hermetic seed-builder image (DOCKER_PSQL=0,
// no docker-compose) against a local pg_dump, while the dev/compose path is
// unchanged. DOCKER_PSQL governs host-vs-docker identically to PsqlCommand:
//   - docker mode: `docker compose exec -T db pg_dump ...` (runs inside the
//     db container; connects over the local socket — env is nil).
//   - host mode: pg_dump on PATH with PG* env from .env (PGHOST/PGPORT/
//     PGUSER/PGPASSWORD/PGSSLMODE via psqlEnv).
//
// Callers append their own flags + target dbname after the prefix and set
// cmd.Stdout (the custom-format dump is binary) + cmd.Dir = projDir + cmd.Env.
func PgDumpCommand(projDir string) (cmdPath string, prefixArgs []string, env []string, err error) {
	if useDockerPsql() {
		return "docker", []string{"compose", "exec", "-T", "db", "pg_dump"}, nil, nil
	}
	hostPath, err := exec.LookPath("pg_dump")
	if err != nil {
		return "", nil, nil, fmt.Errorf("pg_dump not found on host and docker fallback disabled: %w", err)
	}
	hostEnv, err := psqlEnv(projDir)
	if err != nil {
		return "", nil, nil, err
	}
	return hostPath, nil, hostEnv, nil
}

// PgRestoreCommand returns the command path, arg prefix, and environment for
// running pg_restore — the pg_restore analogue of PgDumpCommand (pg_restore lives
// beside pg_dump in the same bin/prefix). It exists so the incremental seed build
// can restore a prior seed dump INSIDE the hermetic seed-builder stage
// (DOCKER_PSQL=0, host pg_restore, no docker-compose) — the compose-based
// restoreVerifyDB path does not work there (STATBUS-116 AC#1, Step 3b). DOCKER_PSQL
// governs host-vs-docker identically to PgDumpCommand:
//   - docker mode: `docker compose exec -T db pg_restore ...` (runs inside the
//     db container; connects over the local socket — env is nil).
//   - host mode: pg_restore on PATH with PG* env from .env (via psqlEnv).
//
// Callers append their own flags + `-d <dbname>` after the prefix, set cmd.Stdin
// to the dump, cmd.Dir = projDir, and cmd.Env. Wrap in runPgRestoreAtomic for the
// --single-transaction atomic contract.
func PgRestoreCommand(projDir string) (cmdPath string, prefixArgs []string, env []string, err error) {
	if useDockerPsql() {
		return "docker", []string{"compose", "exec", "-T", "db", "pg_restore"}, nil, nil
	}
	hostPath, err := exec.LookPath("pg_restore")
	if err != nil {
		return "", nil, nil, fmt.Errorf("pg_restore not found on host and docker fallback disabled: %w", err)
	}
	hostEnv, err := psqlEnv(projDir)
	if err != nil {
		return "", nil, nil, err
	}
	return hostPath, nil, hostEnv, nil
}

// psqlEnv builds the environment for psql from .env file.
//
// Host/port come from CADDY_DB_BIND_ADDRESS + CADDY_DB_PORT (server-internal
// bind, e.g. 127.0.0.1 in private mode). Using SITE_DOMAIN here breaks on
// private-mode servers where Caddy binds :3014 only to loopback.
// Process env still wins (PGHOST=... ./sb migrate up) via the final env pass.
func psqlEnv(projDir string) ([]string, error) {
	envPath := filepath.Join(projDir, ".env")
	f, err := dotenv.Load(envPath)
	if err != nil {
		return nil, fmt.Errorf("load .env: %w", err)
	}

	// Process env overrides .env file — allows PGDATABASE=... ./sb migrate up
	getOr := func(key, fallback string) string {
		if v := os.Getenv(key); v != "" {
			return v
		}
		if v, ok := f.Get(key); ok {
			return v
		}
		return fallback
	}

	dbHost, dbPort, err := dbroute.FromFile(f)
	if err != nil {
		return nil, err
	}

	// PGDATABASE env (operator-standard) wins over POSTGRES_APP_DB (.env default).
	// Note: in the appended env below, the LAST `PGDATABASE=...` entry wins
	// when exec.Command processes duplicates. Without this explicit override
	// the appended `PGDATABASE=<POSTGRES_APP_DB>` shadows any pre-existing
	// PGDATABASE in os.Environ(), silently ignoring the operator's intent.
	dbName := os.Getenv("PGDATABASE")
	if dbName == "" {
		dbName = getOr("POSTGRES_APP_DB", "statbus_local")
	}

	env := os.Environ()
	env = append(env,
		"PGHOST="+dbHost,
		"PGPORT="+dbPort,
		"PGDATABASE="+dbName,
		"PGUSER="+getOr("POSTGRES_ADMIN_USER", "postgres"),
		"PGPASSWORD="+getOr("POSTGRES_ADMIN_PASSWORD", ""),
		"PGSSLMODE=disable",
	)
	return env, nil
}

// runPsql executes a SQL string via psql. Returns stdout+stderr and any error.
func runPsql(projDir string, sql string, extraArgs ...string) (string, error) {
	psqlPath, prefix, env, err := PsqlCommand(projDir)
	if err != nil {
		return "", err
	}

	args := append(prefix, "-v", "ON_ERROR_STOP=on", "-v", "VERBOSITY=verbose")
	args = append(args, extraArgs...)
	// STATBUS-110: exempt migrate's write sessions (ensureMigrationTable, the
	// db.migration bookkeeping INSERT) from the read-only upgrade window.
	args, env = injectReadOnlyExempt(psqlPath, args, env)
	cmd, buildErr := Command(projDir, psqlPath, args...)
	if buildErr != nil {
		return "", fmt.Errorf("construct psql command: %w", buildErr)
	}
	cmd.Env = env
	cmd.Stdin = strings.NewReader(sql)

	out, err := cmd.CombinedOutput()
	if err != nil {
		return string(out), classifyPsqlFailure(string(out), err)
	}
	return string(out), nil
}

// classifyPsqlFailure is the ONE place psql's outcome becomes a typed
// UpFailureClass. It reads two documented signals and nothing else:
//
//   - psql's exit status (app-psql, Exit Status): 3 = a script statement
//     failed under ON_ERROR_STOP, i.e. the SQL itself is wrong
//     (deterministic); 1 = psql's own fatal error; 2 = the connection was
//     lost or never opened. 1 and 2 are transient shapes and MUST stay
//     unclassified: labelling a lost connection "deterministic" makes
//     recovery park on the first blip (STATBUS-349 review, HIGH).
//   - the SQLSTATE psql prints under VERBOSITY=verbose: class 53
//     (insufficient_resources, e.g. 53100 disk full) is a resource failure
//     regardless of exit status.
//
// Anything else (no ExitError at all, an unknown code) is unclassified.
func classifyPsqlFailure(out string, err error) *UpFailure {
	class := UpFailureUnclassified
	if strings.HasPrefix(extractSQLState(out), "53") {
		class = UpFailureResource
	} else {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) && exitErr.ExitCode() == 3 {
			class = UpFailureDeterministic
		}
	}
	return &UpFailure{Class: class, Err: err}
}

var verboseSQLStateRE = regexp.MustCompile(`(?m)(?:ERROR|FATAL):\s+([0-9A-Z]{5}):`)

func extractSQLState(stderr string) string {
	match := verboseSQLStateRE.FindStringSubmatch(stderr)
	if len(match) != 2 {
		return ""
	}
	return match[1]
}

// SetTargetDB captures POSTGRES_APP_DB/PGDATABASE from the process env, then
// points both at dbName for the duration of the caller's operation. Returns
// a restore func the caller MUST defer to put the process env back the way
// it found it. Unconditional — no divergence check.
//
// This is the shared STATBUS-146 primitive behind all four env-clobber
// sites (`./sb migrate up`, `redo`, QueryDB, the seed-verify pipeline's
// migrateNamedDb), so the capture/restore logic can't drift between copies.
// Two of those sites (QueryDB, migrateNamedDb) call this directly: dbName
// there is an explicit, fixed internal parameter the caller's own logic
// chose (e.g. "postgres", "statbus_seed") — NOT resolved from the
// operator's env/config — so refusing on divergence would break the seed
// pipeline and preflight probes every time an operator happened to have an
// unrelated POSTGRES_APP_DB/PGDATABASE exported for something else
// entirely. The other two sites wrap this with OverrideTargetDB below.
//
// Not safe to call concurrently with another call that reads/sets these
// vars in the same process — callers are strictly serial (see QueryDB's
// existing note, which this generalises).
func SetTargetDB(dbName string) (restore func()) {
	prevApp, hadApp := os.LookupEnv("POSTGRES_APP_DB")
	prevPG, hadPG := os.LookupEnv("PGDATABASE")

	// os.Setenv/Unsetenv only fail on an invalid (NUL-containing) key/value;
	// dbName is always an internal, fixed literal (never operator input at
	// this layer) — best-effort, not a reachable error path in practice.
	_ = os.Setenv("POSTGRES_APP_DB", dbName)
	_ = os.Setenv("PGDATABASE", dbName)
	return func() {
		if hadApp {
			_ = os.Setenv("POSTGRES_APP_DB", prevApp)
		} else {
			_ = os.Unsetenv("POSTGRES_APP_DB")
		}
		if hadPG {
			_ = os.Setenv("PGDATABASE", prevPG)
		} else {
			_ = os.Unsetenv("PGDATABASE")
		}
	}
}

// classifyTargetOverride is the PURE STATBUS-146/-150 decision for ONE inherited
// env var. Given the inherited (varName, val), the resolved dbName, the --target
// selector token, and whether --target was passed EXPLICITLY (cobra
// flag.Changed), it returns the loud override log line to emit (empty when none)
// and an error (the 146 refusal; nil when proceeding). Divergence = val is
// non-empty AND != dbName; empty/equal is never divergence. An explicit --target
// turns a divergence into an override-with-log (STATBUS-150); the default-target
// case refuses exactly as 146 shipped. Factored out so the decision matrix is
// unit-testable without touching the process env.
func classifyTargetOverride(varName, val, dbName, targetSelector string, explicitTarget bool) (logLine string, err error) {
	// Empty-string exports count as absent, matching getOr/PsqlCommand's
	// convention (os.Getenv returns "" for both unset and explicitly-empty) —
	// or a leaked `export PGDATABASE=` would trip the guard for no reason.
	if val == "" || val == dbName {
		return "", nil
	}
	if explicitTarget {
		return fmt.Sprintf("overriding inherited %s=%s with explicit --target %s", varName, val, targetSelector), nil
	}
	return "", fmt.Errorf("%s=%s is set but this command targets %s; unset %s, or select a database with --target", varName, val, dbName, varName)
}

// OverrideTargetDB wraps SetTargetDB with STATBUS-146's refuse-on-divergence
// check, for the two operator-facing target-selection entrypoints (`./sb
// migrate up`, `./sb migrate redo`) where dbName was resolved FROM CONFIG
// (ResolveTargetDB) on the operator's behalf. If the operator already
// exported POSTGRES_APP_DB or PGDATABASE to something OTHER than dbName,
// silently overriding it here would discard their override while the
// command went on to report success — against the WRONG database. Refuses
// loudly instead, naming both databases and the `--target` remedy. Already
// unset, or already equal to dbName (e.g. after the documented `eval $(./sb
// config show --postgres)` workflow) → proceeds silently via SetTargetDB.
//
// STATBUS-150 amendment: an EXPLICIT --target (explicitTarget=true, i.e. cobra
// flag.Changed, NOT the flag's default value) WINS over an inherited-but-
// divergent POSTGRES_APP_DB / PGDATABASE — the override proceeds with one loud
// line instead of refusing. Rationale: 146's refusal exists to stop SILENT
// divergence, and a command-line flag is the most explicit intent expression
// there is; psql's own precedence ranks an explicit -d above PGDATABASE (cited
// at PsqlCommand, migrate.go:99-101); and the refusal message advertises
// "--target" as the remedy — honoring it makes that advice true (the guard
// previously refused even when --target WAS given, which wedged CI's
// recreate-seed path: `./sb migrate up --target seed` under an inherited
// PGDATABASE=statbus_test). The default-target case refuses EXACTLY as before.
//
// Do NOT use this at sites where dbName is an explicit, fixed internal
// parameter rather than something resolved from the operator's env/config
// — see SetTargetDB's doc comment for why (QueryDB, migrateNamedDb use
// SetTargetDB directly).
func OverrideTargetDB(dbName, targetSelector string, explicitTarget bool) (restore func(), err error) {
	prevApp, _ := os.LookupEnv("POSTGRES_APP_DB")
	prevPG, _ := os.LookupEnv("PGDATABASE")
	// Order (POSTGRES_APP_DB before PGDATABASE) is preserved from 146 so the
	// refuse message for a single divergent var is byte-identical.
	for _, v := range []struct{ name, val string }{
		{"POSTGRES_APP_DB", prevApp},
		{"PGDATABASE", prevPG},
	} {
		logLine, e := classifyTargetOverride(v.name, v.val, dbName, targetSelector, explicitTarget)
		if e != nil {
			return nil, e
		}
		if logLine != "" {
			fmt.Fprintln(os.Stderr, logLine)
		}
	}
	return SetTargetDB(dbName), nil
}

// QueryDB runs a SQL query against the named PostgreSQL database (overriding
// the default PGDATABASE), returning trimmed stdout. Used by release-side
// preflight probes that need to check state on a SPECIFIC database (e.g.,
// statbus_seed during the seed-stale gate) without requiring the caller to
// juggle PGDATABASE or POSTGRES_APP_DB env vars by hand.
//
// Note on side effects: this function MUTATES the process env (PGDATABASE +
// POSTGRES_APP_DB) for the duration of the call, then restores it via
// defer (see SetTargetDB). It is NOT safe to call concurrently with
// another psql invocation in the same process — the runPsql infra reads
// psqlEnv at call time and would observe whichever env happened to be set
// last. The preflight call sites are strictly serial, so this is fine.
//
// extraArgs are appended to the psql invocation after -v ON_ERROR_STOP=on;
// callers can pass -t / -A / etc. The SQL is sent via stdin per the
// runPsql contract (avoids shell-quoting issues for embedded literals).
func QueryDB(projDir, dbName, sql string, extraArgs ...string) (string, error) {
	if dbName == "" {
		return "", fmt.Errorf("QueryDB: dbName must not be empty")
	}

	defer SetTargetDB(dbName)()

	out, err := runPsql(projDir, sql, extraArgs...)
	if err != nil {
		return out, err
	}
	return strings.TrimSpace(out), nil
}

// ExecOnDB runs exec/DDL SQL against the named database — the exec analogue of
// QueryDB. Same PGDATABASE override + ON_ERROR_STOP=on + stdin delivery, but it
// discards stdout and returns only an error (folding psql's output into the
// error on failure). Use for CREATE/GRANT/ALTER where no result row is expected
// — e.g. the seed-DB creation lifted from dev.sh. Like QueryDB it MUTATES the
// process env for the duration of the call and is NOT concurrency-safe.
func ExecOnDB(projDir, dbName, sql string, extraArgs ...string) error {
	out, err := QueryDB(projDir, dbName, sql, extraArgs...)
	if err != nil {
		return fmt.Errorf("%w\n%s", err, out)
	}
	return nil
}

// runPsqlFile executes a SQL file via psql.
// migrateSubprocessAppNamePrefix tags the migration psql SUBPROCESS's backend
// application_name (task #14). The upgrader, on a migrate TIMEOUT,
// pg_terminate_backend's the orphaned in-container backend by matching this
// prefix (LIKE 'statbus-migrate-sql%') — docker compose exec does NOT forward
// SIGKILL, so a host-side process-group kill of `./sb migrate` leaves the
// in-container psql alive with its transaction open and locks held (a
// commit-after-rollback consistency race). The terminate side matches by PREFIX
// (not exact pid): the terminate runs in the SERVICE process, which cannot know
// the migrate child's pid, and the upgrade-mutex serializes so only one such
// backend can exist. The pid suffix (below) is forensic/uniqueness only.
//
// Distinct from the Go advisory-lock conn's application_name
// ('statbus-migrate-<pid>', set in acquireAdvisoryLock) — that is a SEPARATE
// connection from the psql backend actually running the migration SQL.
// SubprocessAppNamePrefix is exported so the upgrade package's
// terminate-on-timeout (task #14) matches the SAME prefix this package tags
// with — single source of truth for `application_name LIKE 'statbus-migrate-sql%'`.
const SubprocessAppNamePrefix = "statbus-migrate-sql"

// migrateSubprocessAppNamePrefix is the internal alias used within this package.
const migrateSubprocessAppNamePrefix = SubprocessAppNamePrefix

// migrateSubprocessAppName returns the application_name for the migration psql
// subprocess: the match prefix + this process's pid (stable across all files in
// one `migrate up`; forensic only — the terminate side matches by prefix).
func migrateSubprocessAppName() string {
	return fmt.Sprintf("%s-%d", migrateSubprocessAppNamePrefix, os.Getpid())
}

// injectPsqlAppName tags the psql subprocess's backend application_name with
// appName, in whichever PsqlCommand mode is in use:
//   - host (psqlPath != "docker"): append PGAPPNAME=<appName> to env — psql
//     reads PGAPPNAME and sets the backend application_name. args untouched.
//   - docker (psqlPath == "docker"): the host process's env does NOT reach the
//     in-container psql, so pass it via `docker compose exec -e PGAPPNAME=<appName>`
//     — an exec OPTION, inserted right after the "exec" token so it precedes the
//     service name + command. env untouched (it's nil in docker mode).
//
// Pure (no I/O) so both modes are unit-testable.
func injectPsqlAppName(psqlPath string, args, env []string, appName string) ([]string, []string) {
	pgappEnv := "PGAPPNAME=" + appName
	if psqlPath != "docker" {
		return args, append(append([]string{}, env...), pgappEnv)
	}
	// docker compose exec: insert `-e PGAPPNAME=<appName>` immediately after the
	// "exec" token (an option position, before SERVICE + COMMAND).
	out := make([]string, 0, len(args)+2)
	inserted := false
	for i, a := range args {
		out = append(out, a)
		if !inserted && a == "exec" && i+1 < len(args) {
			out = append(out, "-e", pgappEnv)
			inserted = true
		}
	}
	if !inserted {
		// No "exec" token (unexpected shape) — prepend defensively so the flag
		// is still present rather than silently dropped.
		out = append([]string{"-e", pgappEnv}, args...)
	}
	return out, env
}

// migrateReadOnlyExemptOptions is the libpq `options` payload that makes a
// migrate psql session read-write even while the app DB is under the STATBUS-110
// read-only upgrade window (`ALTER DATABASE ... default_transaction_read_only=on`,
// set before the pre-backup DB stop). migrate is the upgrade's OWN writer
// (post-swap migrate, boot-migrate, forward-recovery), so its sessions MUST be
// exempt while EXTERNAL sessions stay blocked. Applied as a connection STARTUP
// option so the very first transaction is already read-write; a no-op when the
// window is inactive (off is the normal state). See doc/read-only-upgrade-window.md.
const migrateReadOnlyExemptOptions = "-c default_transaction_read_only=off"

// injectReadOnlyExempt injects the read-only-window self-exemption into a psql
// invocation, in whichever PsqlCommand mode is in use — mirroring
// injectPsqlAppName, because the host env does NOT reach the in-container psql:
//   - host (psqlPath != "docker"): append a PGOPTIONS env entry, MERGING with any
//     operator-set PGOPTIONS (last-wins over os.Environ()) so we don't clobber it.
//   - docker (psqlPath == "docker"): pass `-e PGOPTIONS=<...>` right after the
//     "exec" token (an option position, before SERVICE + COMMAND); env untouched.
//
// Scoped to migrate's WRITE runners (runPsql + runPsqlFile) — NOT PsqlCommand,
// which is shared with interactive `./sb psql` and install probes that must stay
// subject to the window (write-with-intent only). Harmless on read-only queries.
func injectReadOnlyExempt(psqlPath string, args, env []string) ([]string, []string) {
	opts := migrateReadOnlyExemptOptions
	if existing := os.Getenv("PGOPTIONS"); existing != "" {
		opts = existing + " " + opts
	}
	pgOptEnv := "PGOPTIONS=" + opts
	if psqlPath != "docker" {
		return args, append(append([]string{}, env...), pgOptEnv)
	}
	out := make([]string, 0, len(args)+2)
	inserted := false
	for i, a := range args {
		out = append(out, a)
		if !inserted && a == "exec" && i+1 < len(args) {
			out = append(out, "-e", pgOptEnv)
			inserted = true
		}
	}
	if !inserted {
		out = append([]string{"-e", pgOptEnv}, args...)
	}
	return out, env
}

// PsqlWriteArgs applies the two connection-startup settings required by a
// deliberate product write. It preserves PsqlCommand's host environment and
// forwards both settings through docker compose exec when psql is in the
// database container.
func PsqlWriteArgs(psqlPath string, args, env []string, appName string) ([]string, []string) {
	args, env = injectPsqlAppName(psqlPath, args, env, appName)
	return injectReadOnlyExempt(psqlPath, args, env)
}

// migrateSQLLockStatement opens every migration file's psql session. hashtext('migrate_sql') marks a
// session running migration SQL; it is held until that session ends.
const migrateSQLLockStatement = "SELECT pg_advisory_lock(hashtext('migrate_sql')) AS migrate_sql_locked \\gset\n"

func runPsqlFile(projDir string, filePath string) (string, error) {
	// Harness-only stall site: simulates a migration that runs longer
	// than the upgrader's WatchdogSec budget. When activated via
	// STATBUS_INJECT_AT=migration-slower-than-systemd-unit-timeout,
	// holds here until the harness removes
	// STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE. Validates the Race B fix
	// in applyNewSbUpgrading's WATCHDOG=1 ticker (commit `e6df084b7`): with
	// the migrate subprocess blocked here, the parent upgrader
	// must keep the unit alive via its independent ticker, otherwise
	// systemd's WatchdogSec=120s fires and triggers a restart loop.
	// No-op in production. The hold runs BEFORE psql is invoked so
	// the harness sees a subprocess that has started but not yet
	// produced any output — same observable shape as a migration
	// stuck waiting on a DDL lock.
	inject.StallHere("migration-slower-than-systemd-unit-timeout")

	// Harness-only kill site (C6): simulates the OS / orchestrator
	// killing the process DURING a single migration's execution. Fires
	// AFTER the C12 stall (so a scenario activating one does not
	// shadow the other — STATBUS_INJECT_AT selects a single class,
	// only the matching primitive fires) and BEFORE the psql
	// subprocess is invoked. From the database's perspective the
	// migration's outer transaction is never opened, so there is
	// nothing to roll back; from the install state-machine's
	// perspective the kill produced the same shape as "subprocess
	// killed before completing": flag is whatever the prior step
	// stamped (PostSwap inside applyNewSbUpgrading), binary is the NEW
	// binary, db.migration max version UNCHANGED, no committed schema
	// changes from this migration. Recovery via the next install's
	// recoverFromFlag → resumeNewSb path re-enters applyNewSbUpgrading
	// and the migration applies cleanly (no leftover state to
	// conflict with). Drives scenario 3-postswap-mid-migration-kill.
	//
	// Placement rationale (mirrors the team-lead's spec for #144):
	// at the start of runPsqlFile is the cleanest single point that
	// covers every migration in the loop without adding a kill site
	// per call. runPsqlFile is also invoked from post_restore.sql and
	// Redo, but those paths run only outside an upgrade scenario; a
	// harness that activates this class is running an upgrade.
	inject.KillHere("killed-by-system-during-individual-migration-execution")

	psqlPath, prefix, env, err := PsqlCommand(projDir)
	if err != nil {
		return "", err
	}

	file, err := os.Open(filePath)
	if err != nil {
		return "", fmt.Errorf("open migration file: %w", err)
	}
	defer func() { _ = file.Close() }()

	args := append(prefix, "-v", "ON_ERROR_STOP=on", "-v", "VERBOSITY=verbose")

	// #14: tag the psql backend's application_name so a migrate-timeout can
	// terminate the orphaned in-container backend (see migrateSubprocessAppName).
	// Host mode adds PGAPPNAME to env; docker mode adds `-e PGAPPNAME=` to the
	// exec args (the host env doesn't reach the in-container psql).
	args, env = injectPsqlAppName(psqlPath, args, env, migrateSubprocessAppName())

	// STATBUS-110: exempt this migration-file session from the read-only upgrade
	// window (the app DB is read-only during phase 3; migrate is the upgrade's own
	// writer). Mirrors the app-name injection's host/docker split.
	args, env = injectReadOnlyExempt(psqlPath, args, env)

	// Hardening belt for the DIRECT `./sb migrate up` CLI path (operator /
	// install) — that path runs runPsqlFile with NO outer timeout wrapper, so a
	// single hung statement (a CREATE INDEX wedged on a lock, a runaway query)
	// would run forever. Bound it with a generous 60-min ceiling. NOTE: on the
	// UPGRADE-SERVICE path this is belt-and-suspenders — there the migrate step
	// is already hard-bounded by the OUTER runCommandToLog (CommandContext 5min
	// boot / 30min resume + prepareCmd's process-group SIGKILL, which reaps this
	// psql child since it shares ./sb's process group). The #3 progress-gated
	// watchdog DEFERS during that outer call and relies on the outer bound, NOT
	// on this inner one. This 60-min ceiling is the ultimate backstop for the
	// unwrapped CLI invocation. (plan upgrade-resume-structural-whole.md)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Minute)
	defer cancel()
	cmd, buildErr := CommandContext(ctx, projDir, psqlPath, args...)
	if buildErr != nil {
		return "", fmt.Errorf("construct migration psql command: %w", buildErr)
	}
	cmd.Env = env

	// Mid-transaction inject (cell b — the GREEN control for the commit↔record
	// boundary). When the mid-tx class is active, splice a SQL pause into the
	// OUTER transaction that envelops the migration's statements: prepend an
	// outer BEGIN + the pause so the harness can SIGKILL the psql child AFTER
	// BEGIN, BEFORE COMMIT. The migration file's
	// own leading BEGIN becomes a warned no-op (a WARNING, not an error — so
	// ON_ERROR_STOP does not trip), and its END commits the single outer tx.
	// Env unset → MidTxPauseSQL returns "" → stdin is the unmodified file
	// (production no-op, byte-identical). See inject.MidTxPauseSQL.
	// The session holds hashtext('migrate_sql') exclusively until it ends, so a worker task waits
	// for this migration's SQL even when the ./sb that started it is killed: the Go connection's
	// migrate_up lock goes with ./sb, but this backend runs on until its statements end
	// (worker.process_tasks takes both locks shared; cli/src/worker.cr wait_for_migrate_turn).
	// A session lock, not a transaction lock, so it spans every transaction in the file.
	var stdin io.Reader = io.MultiReader(strings.NewReader(migrateSQLLockStatement), file)
	if pause := inject.MidTxPauseSQL("killed-by-system-during-migration-tx-before-commit"); pause != "" {
		stdin = io.MultiReader(strings.NewReader(migrateSQLLockStatement+"BEGIN;\n"+pause+"\n"), file)
	}
	cmd.Stdin = stdin

	out, err := cmd.CombinedOutput()
	if ctx.Err() == context.DeadlineExceeded {
		return string(out), fmt.Errorf("migration %s exceeded the 60-minute hard timeout (statement hung?): %w", filepath.Base(filePath), err)
	}
	if err != nil {
		return string(out), classifyPsqlFailure(string(out), err)
	}
	return string(out), nil
}

// listMigrationFiles returns sorted, de-duplicated migration files from projDir/migrations/.
// No database interaction; pure filesystem scan + parse.
func listMigrationFiles(projDir string) ([]*MigrationFile, error) {
	patterns := []string{
		filepath.Join(projDir, "migrations", "*.up.sql"),
		filepath.Join(projDir, "migrations", "*.up.psql"),
	}

	var files []string
	for _, p := range patterns {
		matches, _ := filepath.Glob(p)
		files = append(files, matches...)
	}

	var migrations []*MigrationFile
	for _, f := range files {
		mf, err := parseMigrationFile(f)
		if err != nil {
			// STATBUS-138 (two-tier validation): a file whose name is not a valid
			// migration (bad prefix, or a 14-digit that is not a real timestamp — the
			// r17 `99999999999999_*.up.sql`) is NOT a migration: an editor backup, a
			// partial rsync, an operator copy with a mangled prefix. SKIP it with a
			// LOUD warn naming the file — hard-erroring the whole run on a stray is
			// what churns boxes (r17: it made `sb migrate up` fail every pass AND
			// inflated ground-truth's disk-max into a permanent false Behind). This
			// lister is THE single source both the applier (migrate.Up) and the
			// ground-truth comparator (MaxDiskVersion) go through, so a skipped file
			// is invisible to BOTH by construction — they can never disagree on what a
			// migration is. Valid-name files with OTHER defects (duplicate version
			// below; unreadable at apply time) still hard-error. The warn text is a
			// stable, greppable marker. Invalid names are refused where they are
			// written instead: InvalidMigrationFiles, enforced by the repo test
			// TestRepoMigrationFilesAreValid, the .githooks/pre-commit hook and
			// construct_upgrade_target (k7ajs4: an arc fixture named
			// 20261216182999 was skipped here and its upgrade silently completed).
			fmt.Fprintf(os.Stderr, "WARN: ignoring invalid migration file %s: %v\n", filepath.Base(f), err)
			continue
		}
		migrations = append(migrations, mf)
	}
	sort.Slice(migrations, func(i, j int) bool {
		return migrations[i].Version < migrations[j].Version
	})

	seen := make(map[int64]string)
	for _, m := range migrations {
		if prev, ok := seen[m.Version]; ok {
			return nil, fmt.Errorf("duplicate migration version %d: %s and %s", m.Version, prev, filepath.Base(m.Path))
		}
		seen[m.Version] = filepath.Base(m.Path)
	}
	return migrations, nil
}

// MaxDiskVersion returns the highest VALID on-disk (up) migration version — the
// single source of truth for ground truth's "on-disk max" comparison
// (STATBUS-138). It goes through the same listMigrationFiles the applier uses, so
// an invalid-named file (skipped + warned there) is invisible here too: the
// comparator can never read a version the applier would refuse (no permanent
// false Behind), and it counts .up.psql as well as .up.sql (no false AtNew from a
// pending .psql). Returns 0 when there are no valid migrations.
func MaxDiskVersion(projDir string) (int64, error) {
	migrations, err := listMigrationFiles(projDir)
	if err != nil {
		return 0, err
	}
	if len(migrations) == 0 {
		return 0, nil
	}
	return migrations[len(migrations)-1].Version, nil // sorted ascending
}

const ensureMigrationTableSQL = `
DO $$ BEGIN
  IF NOT EXISTS (SELECT FROM pg_tables WHERE schemaname = 'db' AND tablename = 'migration') THEN
    CREATE SCHEMA IF NOT EXISTS db;
    CREATE TABLE db.migration (
      id SERIAL PRIMARY KEY,
      version BIGINT NOT NULL,
      filename TEXT NOT NULL,
      description TEXT NOT NULL,
      applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      duration_ms INTEGER NOT NULL
    );
    CREATE INDEX migration_version_idx ON db.migration(version);
    ALTER TABLE db.migration ENABLE ROW LEVEL SECURITY;
    CREATE POLICY migration_authenticated_read ON db.migration FOR SELECT TO authenticated USING (true);
  END IF;
END $$;`

// listAppliedVersions returns the version numbers recorded in db.migration.
// It first asks the database whether db.migration exists (to_regclass answers
// NULL for a missing table or schema instead of failing): on a fresh database
// it does not, so nothing is applied and the answer is an empty map. Every
// query error is returned as an error (STATBUS-520).
func listAppliedVersions(projDir string) (map[int64]bool, error) {
	existsOut, err := runPsql(projDir, "SELECT to_regclass('db.migration') IS NOT NULL", "-t", "-A")
	if err != nil {
		return nil, fmt.Errorf("check whether db.migration exists: %w", err)
	}
	switch strings.TrimSpace(existsOut) {
	case "f":
		return map[int64]bool{}, nil
	case "t":
	default:
		return nil, fmt.Errorf("check whether db.migration exists: unexpected answer %q", strings.TrimSpace(existsOut))
	}
	appliedOut, err := runPsql(projDir, "SELECT version FROM db.migration ORDER BY version", "-t", "-A")
	if err != nil {
		return nil, fmt.Errorf("query applied migrations: %w", err)
	}
	applied := make(map[int64]bool)
	for _, line := range strings.Split(strings.TrimSpace(appliedOut), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		v, err := strconv.ParseInt(line, 10, 64)
		if err == nil {
			applied[v] = true
		}
	}
	return applied, nil
}

// HasPending reports whether at least one migration file in projDir/migrations/
// has not been applied according to db.migration.
//
// Read-only: does NOT create the db.migration table if it is missing. When the
// table is absent, any migration files on disk count as pending, so a fresh
// database with migrations on disk returns true.
//
// Use this to decide whether ./sb install should run its Migrations step.
// Callers needing idempotent "apply everything pending" semantics should call
// Up() instead, which ensures the table exists and applies the migrations.
func HasPending(projDir string) (bool, error) {
	migrations, err := listMigrationFiles(projDir)
	if err != nil {
		return false, err
	}
	if len(migrations) == 0 {
		return false, nil
	}
	applied, err := listAppliedVersions(projDir)
	if err != nil {
		return false, err
	}
	for _, m := range migrations {
		if !applied[m.Version] {
			return true, nil
		}
	}
	return false, nil
}

// DiskVersions returns every valid on-disk migration version in application
// order. It uses the same lister as Up, MaxDiskVersion, and HasPending so
// callers cannot disagree with the migration engine about which files exist.
func DiskVersions(projDir string) ([]int64, error) {
	migrations, err := listMigrationFiles(projDir)
	if err != nil {
		return nil, err
	}
	versions := make([]int64, 0, len(migrations))
	for _, migration := range migrations {
		versions = append(versions, migration.Version)
	}
	return versions, nil
}

// acquireAdvisoryLock opens a pgx connection and takes a session-scoped
// pg_advisory_lock keyed on `migrate_up`. Holds the lock for the duration
// the returned *pgx.Conn is kept open — callers MUST close it (typically
// via defer) to release the lock.
//
// Serializes every invocation that goes through migrate.Up(), including:
//   - direct CLI: `./sb migrate up`
//   - install's migrations step: install.go → migrate.Up
//   - the upgrader's executeUpgrade step: spawns `./sb migrate up` as
//     a subprocess, which also calls this acquire path
//
// Uses a separate connection from the psql subprocesses that run the
// actual migrations — the advisory lock serializes ACROSS connections by
// key, not by connection. No interference with migration execution.
//
// The lock auto-releases when the connection closes (graceful exit,
// crash, kill). No stale locks possible.
// advisoryLockConnStr builds the pgx connection string for the advisory-lock
// connection. Uses CADDY_DB_BIND_ADDRESS (server-internal bind), not
// SITE_DOMAIN — same rationale as psqlEnv.
func advisoryLockConnStr(f *dotenv.File) (string, error) {
	// Process env wins over .env file — matches psqlEnv's pattern.
	// Critical for `./sb migrate up --target seed` (and `migrate redo`)
	// where the env override must reach the lock connection so the
	// advisory lock is acquired against the same database the
	// migrations run against. Without env-awareness, `--target seed`
	// would migrate against statbus_seed but lock against
	// statbus_local — pg_advisory_lock is per-database, so the lock
	// wouldn't actually serialise concurrent invocations. Plan
	// section R commit 3.
	getOr := func(key, fallback string) string {
		if v := os.Getenv(key); v != "" {
			return v
		}
		if v, ok := f.Get(key); ok {
			return v
		}
		return fallback
	}
	dbHost, dbPort, err := dbroute.FromFile(f)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf(
		"host=%s port=%s dbname=%s user=%s password=%s sslmode=disable",
		dbHost,
		dbPort,
		getOr("POSTGRES_APP_DB", "statbus_local"),
		getOr("POSTGRES_ADMIN_USER", "postgres"),
		getOr("POSTGRES_ADMIN_PASSWORD", ""),
	), nil
}

// AdminConnStr returns a pgx connection string for the admin user, built from
// the .env file in projDir. Uses CADDY_DB_BIND_ADDRESS (server-internal bind)
// for the host — safe for post-step-table operations where Caddy is guaranteed
// running. Callers: install.go post-completion ops (pgx), advisory lock.
func AdminConnStr(projDir string) (string, error) {
	envPath := filepath.Join(projDir, ".env")
	f, err := dotenv.Load(envPath)
	if err != nil {
		return "", fmt.Errorf("load .env: %w", err)
	}
	return advisoryLockConnStr(f)
}

func acquireAdvisoryLock(ctx context.Context, projDir string) (*pgx.Conn, error) {
	connStr, err := AdminConnStr(projDir)
	if err != nil {
		return nil, fmt.Errorf("build advisory lock conn string: %w", err)
	}
	conn, err := pgx.Connect(ctx, connStr)
	if err != nil {
		return nil, fmt.Errorf("connect for advisory lock: %w", err)
	}
	// Tag this session with our PID before acquiring the advisory lock.
	// install.cleanOrphanSessions uses application_name to distinguish a
	// living migrate.Up's parent connection (which can sit idle for many
	// minutes while psql subprocesses run a slow migration) from a zombie
	// session whose owning Go process died. Format: 'statbus-migrate-<pid>'.
	// The cleanup probes liveness via syscall.Kill(pid, 0); a healthy
	// migration's owner is alive and gets skipped, a killed migration's
	// owner is ESRCH and gets terminated.
	if _, tagErr := conn.Exec(ctx, fmt.Sprintf("SET application_name = 'statbus-migrate-%d'", os.Getpid())); tagErr != nil {
		_ = conn.Close(ctx) // best-effort; already erroring out
		return nil, fmt.Errorf("tag advisory lock connection: %w", tagErr)
	}
	// advisory lock objid: hashtext('migrate_up') = -1978276407
	// pg_advisory_lock blocks until acquired: until another migrate up ends, or until the task the
	// worker is running commits (each task holds the lock shared, see worker.process_tasks). Every
	// 30 s it says what it waits for. Ctrl-C while waiting ends the process before any migration
	// runs; the abandoned request ends with the connection and the worker continues.
	stopReporting := reportLockWait(projDir, os.Stderr, lockWaitReportInterval)
	_, err = conn.Exec(ctx, "SELECT pg_advisory_lock(hashtext('migrate_up'))")
	stopReporting()
	if err != nil {
		_ = conn.Close(ctx) // best-effort; already erroring out
		return nil, fmt.Errorf("acquire advisory lock: %w", err)
	}
	return conn, nil
}

// Up applies pending migrations.
// If migrateTo > 0, only apply up to that version.
// If all is false, apply only ONE pending migration — so a multi-migration
// catch-up REQUIRES all=true; passing all=false with many pending silently
// applies just the first (STATBUS-096 gotcha).
//
// NOT from-scratch-runnable on a bare database: the migrations assume the
// create-db baseline (roles + the `auth` schema, etc.) that `./dev.sh create-db`
// / the seed clone establish. A plain `CREATE DATABASE` + Up fails early — e.g.
// `schema "auth" does not exist` at migration 20240102100000. To provision a DB
// at a specific version, create it via create-db/seed first, then Up --to <v>.
func Up(projDir string, migrateTo int64, all bool, verbose bool) error {
	// Count pending migrations before taking the lock: with none pending, migrate up changes no
	// schema and takes no turn from the worker, so the upgrader's boot migrate on a running box
	// never waits for a task (skvfnn). With some pending, take the exclusive lock (it waits for the
	// task the worker is running) and runUp counts again under it.
	pendingBeforeLock, err := countPending(projDir, migrateTo, all)
	if err != nil {
		return err
	}
	if pendingBeforeLock == 0 {
		appliedCount, err := runUpFn(projDir, migrateTo, all, verbose)
		if err != nil {
			return err
		}
		if appliedCount > 0 {
			maybeRebuildTestTemplate(projDir)
		}
		return nil
	}

	// Take the migrate advisory lock to prevent concurrent invocations from
	// racing on the db.migration bookkeeping table. The lock is released
	// BEFORE spawning the test-template rebuild so that the rebuild's own
	// `./sb migrate up` call can re-acquire it without self-deadlocking.
	ctx := context.Background()
	lockConn, err := acquireLockFn(ctx, projDir)
	if err != nil {
		return err
	}

	appliedCount, err := runUpFn(projDir, migrateTo, all, verbose)
	// Explicit close — do NOT defer. The template rebuild spawns
	// `dev.sh create-test-template` which calls `./sb migrate up`, which
	// tries to acquire the same lock. Holding it through the spawn causes
	// a self-deadlock (parent waits for child; child blocks on parent's lock).
	// Best-effort: a Close failure here doesn't change what's reported below
	// (the runUp err, if any, is the actionable one) and Postgres releases a
	// session-scoped advisory lock on connection termination regardless.
	_ = lockConn.Close()
	if err != nil {
		return err
	}

	if appliedCount > 0 {
		maybeRebuildTestTemplate(projDir)
	}
	return nil
}

// Seams for Up's unit tests: production uses the real lock, count and apply.
var (
	acquireLockFn = func(ctx context.Context, projDir string) (io.Closer, error) {
		conn, err := acquireAdvisoryLock(ctx, projDir)
		if err != nil {
			return nil, err
		}
		return pgxCloser{conn}, nil
	}
	runUpFn     = runUp
	countPendFn = countPendingFromDB
)

type pgxCloser struct{ conn *pgx.Conn }

func (c pgxCloser) Close() error { return c.conn.Close(context.Background()) }

func countPending(projDir string, migrateTo int64, all bool) (int, error) {
	return countPendFn(projDir, migrateTo, all)
}

// countPendingFromDB counts the migrations runUp would apply, read-only and without the lock.
func countPendingFromDB(projDir string, migrateTo int64, all bool) (int, error) {
	migrations, err := listMigrationFiles(projDir)
	if err != nil {
		return 0, err
	}
	if len(migrations) == 0 {
		return 0, nil
	}
	applied, err := listAppliedVersions(projDir)
	if err != nil {
		return 0, err
	}
	pending := 0
	for _, m := range migrations {
		if applied[m.Version] || (migrateTo > 0 && m.Version > migrateTo) {
			continue
		}
		pending++
	}
	if !all && pending > 1 {
		pending = 1
	}
	return pending, nil
}

// runUp applies pending migrations and returns the number applied.
// It does NOT rebuild the test template — Up() does that after releasing the lock.
func runUp(projDir string, migrateTo int64, all bool, verbose bool) (int, error) {
	migrations, err := listMigrationFiles(projDir)
	if err != nil {
		return 0, err
	}

	if len(migrations) == 0 {
		reportPendingCountIfRequested(0)
		fmt.Println("Checking database migrations ... ok (no migration files found)")
		return 0, nil
	}

	// Ensure migration table exists (side-effect belongs to Up, NOT HasPending).
	if _, err := runPsql(projDir, ensureMigrationTableSQL); err != nil {
		return 0, fmt.Errorf("ensure migration table: %w", err)
	}

	// STATBUS-533: the extension lifecycle step runs BEFORE pending
	// migrations are computed, on the actual target DB — absent extension
	// creates at the image default, older updates directly to it (with
	// integrity check), newer refuses (never downgrade). Migrations carry
	// schema changes only and can rely on every tracked extension already
	// being at the image default.
	if err := EnsureTrackedExtensions(projDir); err != nil {
		return 0, err
	}

	// Content-hash mismatch sweep — runs BEFORE the pending filter so it
	// catches in-place edits to migrations that are no longer pending.
	// Hard-fails on immutability violations (released-tag rows whose
	// file bytes have changed); emits a remediation error pointing at
	// `./sb migrate redo <version>` for WIP rows. Silent no-op on
	// legacy DBs that haven't yet applied the content_hash column
	// migration. See plan-rc.66 section R.
	if err := eagerContentHashCheck(projDir); err != nil {
		return 0, err
	}

	// Harness-only stall site: representative phase point inside
	// migrate.runUp where the upgrade is committed to running migrations
	// (eager content-hash check passed, about to query applied versions).
	// When activated via STATBUS_INJECT_AT, holds here until the harness
	// removes STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE — long enough for a
	// concurrent ./sb install attempt to observe the active holder PID
	// and trip probe 2 (live-upgrade refusal). No-op in production.
	inject.StallHere("concurrent-install-attempted-during-migrate-up")

	applied, err := listAppliedVersions(projDir)
	if err != nil {
		return 0, err
	}

	// Filter pending
	var pending []*MigrationFile
	for _, m := range migrations {
		if applied[m.Version] {
			continue
		}
		if migrateTo > 0 && m.Version > migrateTo {
			continue
		}
		pending = append(pending, m)
	}

	if !all && len(pending) > 1 {
		pending = pending[:1]
	}
	reportPendingCountIfRequested(len(pending))

	// Apply pending migrations (may be empty — post_restore still needs to run).
	appliedCount := 0
	if len(pending) == 0 {
		fmt.Println("Checking database migrations ... ok (0 pending)")
	}
	// Track whether the content_hash column exists. Initially false
	// before the column-add migration applies; flips to true the moment
	// it does. Re-probe ONLY while we still think it's false — once the
	// column exists we don't pay for redundant probes.
	hasContentHash, err := contentHashColumnExists(projDir)
	if err != nil {
		return 0, err
	}
	for _, m := range pending {
		// Unconditional per-migration log line. Emitted on stdout so the
		// upgrader journal (via runCommandToLog → MultiWriter) and
		// the local terminal both see "migrate is working" without
		// needing --verbose. Each line also flows through progress.Write
		// (PrefixWriter) which fires WATCHDOG=1, so per-migration output
		// also serves as a heartbeat during multi-minute migrations
		// (complements the active-phase WATCHDOG=1 ticker in
		// applyNewSbUpgrading that fires every 30 s independently).
		fmt.Printf("[migrate] Applying %s ...\n", filepath.Base(m.Path))

		if verbose {
			// Newline-terminated. Pre-fix this printf was newline-less,
			// intended as a prefix that an [applied]/[FAILED] suffix
			// would complete on the same line. That works in isolation,
			// but the subsequent `[migrate]   ✔ applied` printf (which
			// fires for every migration, verbose or not, and has its
			// own leading whitespace) crashes onto the same line:
			//
			//   Migration X (desc) [migrate]   ✔ applied  ... in 368ms
			//   [applied] (368ms)
			//
			// Adding the \n keeps each piece on its own line; the
			// existing [applied]/[FAILED]/[empty-skipped] suffix
			// structures land as their own lines too.
			fmt.Printf("Migration %d (%s)\n", m.Version, m.Description)
		}

		start := time.Now()
		out, err := runPsqlFile(projDir, m.Path)
		durationMs := time.Since(start).Milliseconds()
		elapsed := time.Since(start).Round(time.Millisecond)

		if err != nil {
			if verbose {
				fmt.Println("[FAILED]")
				fmt.Println(out)
			}
			fmt.Printf("[migrate] Applying %s ... failed after %s\n", filepath.Base(m.Path), elapsed)
			return 0, fmt.Errorf("migration %d (%s) failed: %w\n%s", m.Version, filepath.Base(m.Path), err, out)
		}

		// Canonical Layer 2 injection site. The migration's outer
		// transaction has just committed (runPsqlFile above returned
		// nil) but the db.migration INSERT below has not yet run —
		// the ~ms window where SIGKILL leaves a committed-but-unrecorded
		// migration. Forward-recovery on this state fails deterministically
		// ("relation already exists" on re-run); only rsync-restore
		// can complete recovery coherently.
		//
		// Modeled as two stall classes — the harness picks the target
		// PID (subprocess for Layer 0 in-process recovery, parent for
		// Layer 2 next-install recovery) and sends real SIGKILL.
		// Real signal semantics (WIFEXITED=0, WTERMSIG=SIGKILL,
		// systemd-recorded terminal state) differ observably from
		// in-process os.Exit(137), so the scenarios drive both code
		// paths via genuine signals. Drives the scenario 3-postswap-migrate-killed-after-commit SIGKILL
		// harness validation pending in the install-recovery harness.
		// Exactly one of these stalls is active per run
		// (STATBUS_INJECT_AT picks); the other is a no-op.
		inject.StallHere("migrate-subprocess-killed-after-commit-before-recorded")
		inject.StallHere("upgrade-service-parent-killed-after-commit-before-recorded")

		// Re-probe content_hash column existence AFTER apply only while
		// we still think it's false — the just-applied migration may have
		// added the column. Stops probing once the column exists.
		if !hasContentHash {
			if nowHas, _ := contentHashColumnExists(projDir); nowHas {
				hasContentHash = true
				// STATBUS-116 Part A: the column-add migration just backfilled
				// its 344 frozen April-26 hash literals. Re-stamp any that
				// disagree with the current on-disk file, so a sanctioned
				// in-place edit of a pre-column migration leaves a from-empty
				// build's ledger consistent by construction.
				if err := restampBackfilledHashes(projDir); err != nil {
					return 0, fmt.Errorf("re-stamp backfilled content hashes: %w", err)
				}
			}
		}

		// Record success. Two INSERT shapes:
		//  - Pre-content_hash-column: legacy fields only. Used while
		//    applying migrations 1..N-1 of the column-add migration on
		//    a fresh DB. The column-add migration (20260426220000)
		//    backfills these rows in the same transaction.
		//  - Post-content_hash-column: include the hash. NOT NULL
		//    constraint requires it. Hash is computed from the file
		//    bytes that just ran.
		var insertErr error
		if hasContentHash {
			hash, hashErr := sha256File(m.Path)
			if hashErr != nil {
				return 0, fmt.Errorf("hash migration %d (%s): %w", m.Version, filepath.Base(m.Path), hashErr)
			}
			recordSQL := `INSERT INTO db.migration (version, filename, description, duration_ms, content_hash) VALUES (:version, :'filename', :'description', :duration_ms, :'content_hash')`
			_, insertErr = runPsql(projDir, recordSQL,
				"-v", fmt.Sprintf("version=%d", m.Version),
				"-v", "filename="+filepath.Base(m.Path),
				"-v", "description="+m.Description,
				"-v", fmt.Sprintf("duration_ms=%d", durationMs),
				"-v", "content_hash="+hash,
			)
		} else {
			recordSQL := `INSERT INTO db.migration (version, filename, description, duration_ms) VALUES (:version, :'filename', :'description', :duration_ms)`
			_, insertErr = runPsql(projDir, recordSQL,
				"-v", fmt.Sprintf("version=%d", m.Version),
				"-v", "filename="+filepath.Base(m.Path),
				"-v", "description="+m.Description,
				"-v", fmt.Sprintf("duration_ms=%d", durationMs),
			)
		}
		if insertErr != nil {
			return 0, fmt.Errorf("record migration %d: %w", m.Version, insertErr)
		}

		// Harness-only kill site (C7): simulates the OS / orchestrator
		// killing the process BETWEEN migration N (just recorded — INSERT
		// completed) and the start of migration N+1's iteration (next
		// loop turn). At kill time: migration N is FULLY APPLIED and its
		// db.migration row is committed; migration N+1 has NOT started.
		// The harness ensures ≥ 2 pending migrations so the "between"
		// point exists.
		//
		// Recovery via the next install's recoverFromFlag → resumeNewSb
		// → applyNewSbUpgrading re-entry → migrate.Up: forward-recovery resumes
		// from the unrecorded pending set (N+1 onwards) and applies them
		// cleanly. No partial state to reconcile since N's transaction
		// committed and N+1's never opened.
		//
		// Placement rationale (mirrors team-lead's #150 spec): inside
		// runUp's `for _, m := range pending` loop, AFTER the
		// db.migration INSERT for the CURRENT migration succeeds and
		// BEFORE the loop's next iteration begins runPsqlFile for the
		// NEXT migration. Co-located with the canonical C1/C2 stall
		// sites at the same "between" boundary so the topology of
		// per-migration injection sites stays readable in one place.
		// No-op in production. Drives scenario 3-postswap-between-migrations-kill.
		inject.KillHere("killed-by-system-between-migrations")

		fmt.Printf("[migrate] Applying %s ... ok (%s)\n", filepath.Base(m.Path), elapsed)

		if verbose {
			fmt.Printf("[applied] (%dms)\n", durationMs)
		}
		appliedCount++
	}

	// Notify PostgREST. STATBUS-187 #12 (architect ruling, ticket comment
	// #9): ACCEPT-DOCUMENTED — self-correcting by construction, not a
	// behavior-change candidate. A failed NOTIFY leaves PostgREST's
	// schema cache stale until its next reload/config-change cycle, which
	// re-sends the same NOTIFY; no decision reads the outcome in between,
	// and migrations are already applied regardless.
	if appliedCount > 0 {
		_, _ = runPsql(projDir, "NOTIFY pgrst, 'reload config'; NOTIFY pgrst, 'reload schema';")
		fmt.Printf("Applying database migrations ... ok (%d applied)\n", appliedCount)
	}

	// Run post-restore fixups: idempotent repairs for state that
	// pg_dump/pg_restore cannot preserve (cluster-level role grants,
	// extension function search_path overrides). Always runs — even
	// when no pending migrations — because seed restore alone
	// can break these things.
	postRestore := filepath.Join(projDir, "migrations", "post_restore.sql")
	if _, err := os.Stat(postRestore); err == nil {
		if verbose {
			fmt.Println("Applying post-restore database fixes ...")
		}
		if out, err := runPsqlFile(projDir, postRestore); err != nil {
			// STATBUS-116 doc-025 D: HARD-FAIL, not warn. post_restore holds
			// idempotent, admin-run repairs REQUIRED for correctness (cluster-level
			// role GUCs + grants that pg_dump cannot carry). Every statement is
			// idempotent and runs as admin, so a failure means the box is genuinely
			// broken — fail-fast-actionable (the silently-lost safeupdate guard is
			// the standing proof of what warn-only costs).
			return appliedCount, fmt.Errorf("post_restore.sql failed: %w\n%s", err, out)
		}
		if verbose {
			fmt.Println("Applying post-restore database fixes ... ok")
		}
	}

	return appliedCount, nil
}

// maybeRebuildTestTemplate recreates the statbus_test_template database in
// development mode when the template already exists. Called from Up() AFTER
// the advisory lock has been released so that the spawned `dev.sh
// create-test-template` process (which calls `./sb migrate up` internally)
// can acquire the lock without deadlocking.
func maybeRebuildTestTemplate(projDir string) {
	// Guard: skip if we ARE migrating the template (prevents recursion when
	// create-test-template calls ./sb migrate up on the template database).
	targetDB := os.Getenv("POSTGRES_APP_DB")
	if targetDB == "" {
		targetDB = os.Getenv("PGDATABASE")
	}
	if strings.Contains(targetDB, "test_template") {
		return
	}

	envPath := filepath.Join(projDir, ".env")
	f, err := dotenv.Load(envPath)
	if err != nil {
		return
	}
	mode, ok := f.Get("CADDY_DEPLOYMENT_MODE")
	if !ok || mode != "development" {
		return
	}

	templateName := "statbus_test_template"
	out, _ := runPsql(projDir, fmt.Sprintf(
		"SELECT 1 FROM pg_database WHERE datname = '%s'", templateName), "-t", "-A")
	if strings.TrimSpace(out) != "1" {
		return
	}

	devsh := filepath.Join(projDir, "dev.sh")
	if _, err := os.Stat(devsh); err != nil {
		return
	}

	fmt.Printf("Recreating stale test template %s...\n", templateName)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "./dev.sh", "create-test-template")
	cmd.Dir = projDir
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		fmt.Fprintf(os.Stderr, "Warning: failed to recreate test template: %v\n", err)
	}
}

// runPsqlFn indirects runPsql for the WHOLE Down() function (STATBUS-187
// #8/#9's oracle): a package-level var, not a parameter, so Down()'s
// signature is unchanged and production code always runs through the real
// runPsql, but a test can substitute a stub returning a controlled error at
// any of Down()'s ledger-write sites (the two per-version DELETEs, the
// full-rollback DROP) to prove the hard-fail actually aborts the loop
// rather than continuing to compound the divergence.
var runPsqlFn = runPsql

// Down rolls back migrations.
// If migrateTo > 0, roll back all migrations >= that version.
// If all is true, roll back all. Otherwise roll back just the last one.
func Down(projDir string, migrateTo int64, all bool, verbose bool) error {
	// Check if migration table exists
	checkOut, err := runPsqlFn(projDir, "SELECT EXISTS (SELECT FROM pg_tables WHERE schemaname = 'db' AND tablename = 'migration')", "-t", "-A")
	if err != nil || strings.TrimSpace(checkOut) != "t" {
		fmt.Println("No migrations to roll back - migration table doesn't exist")
		return nil
	}

	// Get migrations to roll back
	var query string
	if migrateTo > 0 {
		query = fmt.Sprintf("SELECT version FROM db.migration WHERE version >= %d ORDER BY version DESC", migrateTo)
	} else if all {
		query = "SELECT version FROM db.migration ORDER BY version DESC"
	} else {
		query = "SELECT version FROM db.migration ORDER BY version DESC LIMIT 1"
	}

	versionsOut, err := runPsqlFn(projDir, query, "-t", "-A")
	if err != nil {
		return fmt.Errorf("query migrations to roll back: %w", err)
	}

	var versions []int64
	for _, line := range strings.Split(strings.TrimSpace(versionsOut), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		v, err := strconv.ParseInt(line, 10, 64)
		if err == nil {
			versions = append(versions, v)
		}
	}

	if len(versions) == 0 {
		fmt.Println("Checking database migrations to roll back ... ok (0 pending)")
		return nil
	}

	// STATBUS-329: refuse atomically, before any rollback SQL runs, if any
	// migration in this whole batch (down = 1; down all / --to = a range) is
	// RELEASED. See releasedMigrationDownGuard's doc comment for the full
	// rationale and the shared-definition contract.
	if err := releasedMigrationDownGuard(projDir, versions); err != nil {
		return err
	}

	appliedCount := 0
	for _, version := range versions {
		downPath, err := findDownFile(projDir, version)
		if err != nil {
			return fmt.Errorf("missing down migration for version %d", version)
		}

		mf, err := parseMigrationFile(downPath)
		if err != nil {
			return err
		}

		if verbose {
			// Newline-terminated (see Up()'s identical printf for the
			// rationale — pre-fix the missing newline jammed this
			// prefix onto subsequent log lines).
			fmt.Printf("Migration %d (%s)\n", version, mf.Description)
		}

		// Check if file is empty
		info, err := os.Stat(downPath)
		if err != nil {
			return err
		}
		if info.Size() == 0 {
			if verbose {
				fmt.Println("[empty - skipped]")
			}
			deleteSQL := fmt.Sprintf("DELETE FROM db.migration WHERE version = %d", version)
			// STATBUS-187 #8/#9 (architect ruling, ticket comment #9):
			// HARD-FAIL. The ledger is the ground-truth input to migrate
			// up's re-apply decision and STATBUS-039's observed-state
			// direction oracle (MAX(version) feeds Behind/AtTarget) — a
			// silently-failed DELETE leaves this version recorded as still
			// applied even though its (empty) down-migration path was
			// taken, and every downstream read now lies. Return
			// immediately: continuing the loop would compound the
			// divergence across further versions.
			if _, err := runPsqlFn(projDir, deleteSQL); err != nil {
				return fmt.Errorf("rollback %d: migration file is empty but the ledger DELETE failed: %w — the migration ledger still records it as applied; the ledger now lies to migrate up and to observed-state", version, err)
			}
			appliedCount++
			continue
		}

		if verbose {
			fmt.Printf("Rolling back migration %s ...\n", filepath.Base(downPath))
		}

		start := time.Now()
		out, err := runPsqlFile(projDir, downPath)
		durationMs := time.Since(start).Milliseconds()

		if err != nil {
			if verbose {
				fmt.Println("[FAILED]")
				fmt.Println(out)
			}
			return fmt.Errorf("rollback %d (%s) failed: %w\n%s", version, filepath.Base(downPath), err, out)
		}

		// Remove migration record. STATBUS-187 #8/#9 (architect ruling,
		// ticket comment #9): HARD-FAIL. Same ledger-ground-truth reasoning
		// as the empty-file branch above — a silently-failed DELETE here
		// leaves db.migration showing this version as still applied even
		// though runPsqlFile above just rolled it back: schema reverted
		// but the migration ledger still records it as applied, so the
		// ledger now lies to migrate up and to observed-state. Return
		// immediately; continuing would compound the divergence across
		// further versions.
		deleteSQL := fmt.Sprintf("DELETE FROM db.migration WHERE version = %d", version)
		if _, err := runPsqlFn(projDir, deleteSQL); err != nil {
			return fmt.Errorf("rollback %d (%s): schema reverted but the ledger DELETE failed: %w — the migration ledger still records it as applied; the ledger now lies to migrate up and to observed-state", version, filepath.Base(downPath), err)
		}

		if verbose {
			fmt.Printf("Rolling back migration %s ... ok (%dms)\n", filepath.Base(downPath), durationMs)
		}
		appliedCount++
	}

	// Clean up schema if full rollback. STATBUS-187 #8/#9 (architect
	// ruling, ticket comment #9): HARD-FAIL — same ledger-write reasoning
	// as the per-version DELETEs above. A failed DROP leaves db.migration
	// (the ledger table itself) behind when the caller expected a full
	// teardown; a later fresh install/migrate reading this box would find
	// a stale ledger instead of the clean slate the operation promised.
	if all && migrateTo == 0 {
		if _, err := runPsqlFn(projDir, "DROP TABLE IF EXISTS db.migration; DROP SCHEMA IF EXISTS db CASCADE;"); err != nil {
			return fmt.Errorf("full rollback: could not drop the migration ledger table/schema: %w — db.migration and/or schema db were left behind instead of the full teardown the caller requested", err)
		}
		if verbose {
			fmt.Println("Removing migration tracking table and schema ... ok")
		}
	}

	// Notify PostgREST. STATBUS-187 #12 (architect ruling, ticket comment
	// #9): ACCEPT-DOCUMENTED — same self-correcting shape as the
	// forward-apply path above; a failed NOTIFY here is re-sent on the
	// next reload/config-change cycle.
	if appliedCount > 0 {
		_, _ = runPsqlFn(projDir, "NOTIFY pgrst, 'reload config'; NOTIFY pgrst, 'reload schema';")
		fmt.Printf("Rolling back database migrations ... ok (%d rolled back)\n", appliedCount)
	}

	return nil
}

// New creates a new migration file pair.
func New(projDir string, description string, extension string) error {
	if description == "" {
		return fmt.Errorf("migration description is required (use --description)")
	}

	timestamp := time.Now().UTC().Format("20060102150405")
	safeDesc := strings.ToLower(description)
	// Strip issue-number references like "(#31)" or "#31" before slugging so
	// they don't appear as trailing _31_ artifacts in the filename.
	safeDesc = regexp.MustCompile(`\s*\(#\d+\)\s*|\s*#\d+`).ReplaceAllString(safeDesc, "")
	safeDesc = regexp.MustCompile(`[^a-z0-9]+`).ReplaceAllString(safeDesc, "_")
	safeDesc = strings.Trim(safeDesc, "_")

	if extension == "" {
		extension = "sql"
	}

	upFile := filepath.Join(projDir, "migrations", fmt.Sprintf("%s_%s.up.%s", timestamp, safeDesc, extension))
	downFile := filepath.Join(projDir, "migrations", fmt.Sprintf("%s_%s.down.%s", timestamp, safeDesc, extension))

	upContent := fmt.Sprintf("-- Migration %s: %s\nBEGIN;\n\n-- Add your migration SQL here\n\nEND;\n", timestamp, description)
	downContent := fmt.Sprintf("-- Down Migration %s: %s\nBEGIN;\n\n-- Add your down migration SQL here\n\nEND;\n", timestamp, description)

	if err := os.WriteFile(upFile, []byte(upContent), 0644); err != nil {
		return err
	}
	if err := os.WriteFile(downFile, []byte(downContent), 0644); err != nil {
		return err
	}

	fmt.Println("Created new migration files:")
	fmt.Printf("  %s\n", upFile)
	fmt.Printf("  %s\n", downFile)
	return nil
}

// PsqlArgs returns the psql command args and environment needed to connect.
// Used by `sb psql` to exec into psql with the right connection settings.
// Returns (fullArgs, env, error) where fullArgs[0] is the argv[0] name.
func PsqlArgs(projDir string) ([]string, []string, error) {
	psqlPath, prefix, env, err := PsqlCommand(projDir)
	if err != nil {
		return nil, nil, err
	}
	// Build full args: [argv0, prefix...]
	// For host psql: ["psql"]
	// For docker: ["docker", "compose", "exec", "-T", "db", "psql", "-U", user, "-d", db]
	args := append([]string{filepath.Base(psqlPath)}, prefix...)
	return args, env, nil
}

// PsqlProjectDir is a convenience to get projDir for psql commands.
func PsqlProjectDir() string {
	return config.ProjectDir()
}

// ResolveTargetDB maps a `--target {dev,seed}` flag to the actual
// PostgreSQL database name read from .env. Used by `./sb migrate up
// --target` and `./sb migrate redo --target` to centralise the
// dev↔POSTGRES_APP_DB / seed↔POSTGRES_SEED_DB resolution.
//
// Returns a clear error when target is unrecognised, when .env can't
// be loaded, or when --target seed is requested but POSTGRES_SEED_DB
// hasn't been configured (operator hasn't regenerated .env after
// pulling commit 3 of the seed feature).
func ResolveTargetDB(projDir, target string) (string, error) {
	if target == "" {
		target = "dev"
	}
	if target != "dev" && target != "seed" {
		return "", fmt.Errorf("--target must be 'dev' or 'seed', got %q", target)
	}
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", fmt.Errorf("load .env: %w", err)
	}
	switch target {
	case "seed":
		v, ok := f.Get("POSTGRES_SEED_DB")
		if !ok || v == "" {
			return "", fmt.Errorf("POSTGRES_SEED_DB not configured in .env. " +
				"Regenerate config to materialise it: `./sb config generate`")
		}
		return v, nil
	case "dev":
		v, ok := f.Get("POSTGRES_APP_DB")
		if !ok || v == "" {
			return "", fmt.Errorf("POSTGRES_APP_DB not configured in .env. " +
				"Regenerate config: `./sb config generate`")
		}
		return v, nil
	}
	return "", fmt.Errorf("unreachable: target %q", target)
}

// ── content_hash machinery (plan-rc.66 section R, commit 2/4) ───────────────
//
// db.migration.content_hash carries sha256(file bytes at apply time) for
// every tracked migration. The runner uses it to detect in-place edits to
// already-applied migrations — the rc63-fixes immutability violation
// pattern.
//
// Backfill is structural, not lazy: migration 20260426220000 hardcodes
// one UPDATE per prior version inside its body, then sets the column
// NOT NULL. After the migration applies, every db.migration row has a
// non-null hash and the constraint forbids any future NULL. The runner
// stamps the hash on every subsequent INSERT (apply + redo).
//
// Per-call helpers:
//   - eagerContentHashCheck — runs at the top of every `migrate up`,
//     BEFORE pending-only filtering, so it catches edits to migrations
//     that are no longer pending. Compares stored hash to live file
//     bytes; on mismatch, branches on whether the migration is in a
//     released tag.
//
// The eager check is a silent no-op when the content_hash column
// doesn't yet exist (legacy DB pre-rc.67-migration; the column will
// be added during the apply pass that follows). Cheap
// information_schema probe per call.

// sha256File reads the file's bytes and returns lowercase hex sha256.
func sha256File(path string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	h := sha256.Sum256(data)
	return hex.EncodeToString(h[:]), nil
}

// contentHashColumnExists probes information_schema for the column.
// Returns false (no error) when the column, the table or the schema does not
// exist yet: information_schema answers that without failing, so every query
// error is a real error.
func contentHashColumnExists(projDir string) (bool, error) {
	out, err := runPsql(projDir,
		"SELECT EXISTS (SELECT FROM information_schema.columns WHERE table_schema='db' AND table_name='migration' AND column_name='content_hash')",
		"-t", "-A")
	if err != nil {
		return false, fmt.Errorf("probe content_hash column: %w", err)
	}
	return strings.TrimSpace(out) == "t", nil
}

// findUpFile returns the path to the up.sql or up.psql file for a given
// migration version. Both extensions are valid migration shapes (see
// listMigrationFiles); callers that resolve files by version must accept
// either. Returns an error when neither exists.
func findUpFile(projDir string, version int64) (string, error) {
	for _, ext := range []string{"sql", "psql"} {
		pattern := filepath.Join(projDir, "migrations", fmt.Sprintf("%d_*.up.%s", version, ext))
		if matches, _ := filepath.Glob(pattern); len(matches) > 0 {
			return matches[0], nil
		}
	}
	return "", fmt.Errorf("no up.{sql,psql} file for version %d", version)
}

// findDownFile is the down-migration counterpart to findUpFile.
func findDownFile(projDir string, version int64) (string, error) {
	for _, ext := range []string{"sql", "psql"} {
		pattern := filepath.Join(projDir, "migrations", fmt.Sprintf("%d_*.down.%s", version, ext))
		if matches, _ := filepath.Glob(pattern); len(matches) > 0 {
			return matches[0], nil
		}
	}
	return "", fmt.Errorf("no down.{sql,psql} file for version %d", version)
}

// shortHash truncates a hex hash to 8 chars for human-readable logs.
func shortHash(s string) string {
	if len(s) > 8 {
		return s[:8]
	}
	return s
}

// LedgerHashMismatch is a db.migration row whose recorded content_hash disagrees
// with the sha256 of the on-disk up-migration file.
type LedgerHashMismatch struct {
	Version    int64
	StoredHash string
	LiveHash   string
	File       string
}

// ledgerHashMismatchRows is the PURE core (Docker/DB-free, unit-tested): given
// the raw "version|content_hash" rows text of a db.migration ledger, return the
// rows whose recorded hash != sha256(on-disk up-migration file). Rows with no
// on-disk file (findUpFile miss — a migration deleted at HEAD) are SKIPPED as
// harmless orphans (they can never re-run; eagerContentHashCheck skips them the
// same way).
func ledgerHashMismatchRows(projDir, rowsOut string) ([]LedgerHashMismatch, error) {
	var out []LedgerHashMismatch
	for _, line := range strings.Split(strings.TrimSpace(rowsOut), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "|", 2)
		if len(parts) != 2 {
			continue
		}
		version, perr := strconv.ParseInt(parts[0], 10, 64)
		if perr != nil {
			continue
		}
		stored := strings.TrimSpace(parts[1])
		filePath, ferr := findUpFile(projDir, version)
		if ferr != nil {
			continue // file-less orphan → skip (harmless; can never re-run)
		}
		live, herr := sha256File(filePath)
		if herr != nil {
			return nil, fmt.Errorf("hash %s: %w", filePath, herr)
		}
		if live != stored {
			out = append(out, LedgerHashMismatch{Version: version, StoredHash: stored, LiveHash: live, File: filepath.Base(filePath)})
		}
	}
	return out, nil
}

// LedgerContentHashMismatches returns the mismatches in dbName's db.migration
// ledger vs the on-disk files (STATBUS-116 Part B — DumpSeed's publish gate). A
// non-empty result means the seed is inconsistent and must NOT be published.
func LedgerContentHashMismatches(projDir, dbName string) ([]LedgerHashMismatch, error) {
	rowsOut, err := QueryDB(projDir, dbName,
		"SELECT version || '|' || COALESCE(content_hash, '<NULL>') FROM db.migration ORDER BY version",
		"-t", "-A")
	if err != nil {
		return nil, fmt.Errorf("query %s db.migration content_hash: %w", dbName, err)
	}
	return ledgerHashMismatchRows(projDir, rowsOut)
}

// FormatContentHashRefusal renders the actionable REFUSING diagnostic for one
// or more content_hash mismatches (STATBUS-292). A stored-vs-live hash
// mismatch has TWO possible causes and only a human can tell them apart:
//   - a deliberate WIP edit to a migration not yet released — recoverable via
//     `./sb migrate redo <version>`.
//   - an immutability violation on an ALREADY-RELEASED migration — redo is
//     the WRONG move (boxes have applied the original bytes); the only
//     correct remedy is a forward repair migration (AGENTS.md, STATBUS-172).
//
// The tool cannot distinguish the two automatically (that judgement needs a
// human to check whether the version is in a tagged release), so this names
// BOTH branches and how to act on each, rather than guessing or leaving a
// bare "stale" dead end. caller is the human-readable command name printed
// in the diagnostic and used to build the "re-run" hint (e.g.
// "./dev.sh generate-doc-db").
func FormatContentHashRefusal(caller string, mismatches []LedgerHashMismatch) string {
	var msg strings.Builder
	fmt.Fprintf(&msg, "REFUSING (%s): %d migration(s) no longer match the content_hash recorded when applied:\n", caller, len(mismatches))
	for _, m := range mismatches {
		fmt.Fprintf(&msg, "  - migration %d (%s): ledger %s != file %s\n", m.Version, m.File, shortHash(m.StoredHash), shortHash(m.LiveHash))
	}
	fmt.Fprintf(&msg, "\n")
	fmt.Fprintf(&msg, "  If this is a WIP migration you edited deliberately:\n")
	fmt.Fprintf(&msg, "      ./sb migrate redo <version>     then re-run %s\n", caller)
	fmt.Fprintf(&msg, "\n")
	fmt.Fprintf(&msg, "  If a version above is already RELEASED, this is an immutability violation and\n")
	fmt.Fprintf(&msg, "  redo is the WRONG move — boxes have applied the original. The remedy is a\n")
	fmt.Fprintf(&msg, "  forward repair migration (AGENTS.md, STATBUS-172).\n")
	return strings.TrimRight(msg.String(), "\n")
}

// restampBackfilledHashes (STATBUS-116 Part A) corrects db.migration rows on the
// CURRENT connection (the DB being migrated) whose recorded content_hash
// disagrees with the current on-disk file. Called at the content_hash column
// false→true flip in runUp — right after the column-add migration (20260426220000)
// backfills its 344 hash literals frozen at April 26. A later SANCTIONED in-place
// edit of a pre-column migration (e.g. the STATBUS-116 ORDER-BY fix to
// 20260218215337) changes the file but not the frozen literal; re-stamping here
// keeps a from-empty build's ledger consistent BY CONSTRUCTION, so the released
// backfill migration NEVER needs literal maintenance (editing it would recurse
// the in-place-edit class).
func restampBackfilledHashes(projDir string) error {
	rowsOut, err := runPsql(projDir,
		"SELECT version || '|' || COALESCE(content_hash, '<NULL>') FROM db.migration ORDER BY version",
		"-t", "-A")
	if err != nil {
		return fmt.Errorf("query content_hash rows for re-stamp: %w", err)
	}
	mm, err := ledgerHashMismatchRows(projDir, rowsOut)
	if err != nil {
		return err
	}
	for _, m := range mm {
		if _, err := runPsql(projDir,
			"UPDATE db.migration SET content_hash = :'h' WHERE version = :v",
			"-v", "h="+m.LiveHash, "-v", fmt.Sprintf("v=%d", m.Version)); err != nil {
			return fmt.Errorf("re-stamp content_hash for migration %d: %w", m.Version, err)
		}
		fmt.Printf("[migrate]   ⟳ re-stamped backfilled content_hash for migration %d (%s): %s → %s\n",
			m.Version, m.File, shortHash(m.StoredHash), shortHash(m.LiveHash))
	}
	return nil
}

// ErrStaleRestoredMigration reports that a restored/cached base's ledger
// content_hash for a migration disagrees with the on-disk file, in a context
// where that disagreement cannot be a live human edit. Two producers:
//   - channelSeedBuild (STATBUS-116 Part C): the hermetic seed-builder has no
//     .git, so ANY mismatch there means the restored prior seed is stale.
//   - channelLocalDev/default, released-migration branch (STATBUS-156): the
//     migration file is clean (release.FileIsDirty == false), so the mismatch
//     can only mean the caller's cached state (e.g. `./dev.sh recreate-seed`'s
//     restored prior seed) predates a legitimately merged retroactive fix.
//
// Both callers (`sb db seed build`, `./dev.sh recreate-seed`'s catch-up)
// catch it via errors.As and fall back to a FULL rebuild rather than
// proceeding on — or refusing over — a stale incremental base. Carries no
// git dependency of its own.
type ErrStaleRestoredMigration struct {
	Version    int64
	StoredHash string
	LiveHash   string
}

func (e *ErrStaleRestoredMigration) Error() string {
	return fmt.Sprintf("cached migration state is stale on migration %d: ledger content_hash %s != on-disk file %s "+
		"— the base must be discarded and rebuilt full",
		e.Version, shortHash(e.StoredHash), shortHash(e.LiveHash))
}

// ExitStaleRestoredMigration (STATBUS-156) is `./sb migrate up`'s dedicated
// process exit code for ErrStaleRestoredMigration, DISTINCT from and
// unrelated to the STATBUS-046 A/B/C production exit-code contract in
// exit_codes.go (that contract is the upgrader's Phase-3 classifier
// surface; this one is a dev-tooling-only signal for `./dev.sh recreate-seed`,
// which runs `./sb migrate up` as a separate process and cannot see the Go
// error type across that boundary). `sb db seed build` doesn't need this — it
// calls migrate.Up in-process and catches the typed error directly via
// errors.As. `runMigrateUp` (cli/cmd/migrate.go) os.Exits with this code
// specifically so the dev.sh caller can check $? without ever parsing stderr
// text (the same text-as-DATA-never-text-as-CLASSIFIER discipline as the
// A/B/C contract, just a separate surface).
const ExitStaleRestoredMigration = 21

// restampVettedMigration updates db.migration.content_hash for `version` to the
// live file hash and prints the single loud re-stamp line. It is the shared
// action of the branch that trusts the bless — the channelRelease case
// (a cut release the box is applying); the channelEdge content-recognition arm
// that once shared it retired with the edge channel itself
// branch (STATBUS-166: on-disk bytes that exactly match a cut release's bytes) —
// so both re-stamp AND announce identically. One definition, no drift.
func restampVettedMigration(projDir string, version int64, storedHash, liveHash string) error {
	if _, err := runPsql(projDir, fmt.Sprintf(
		"UPDATE db.migration SET content_hash = '%s' WHERE version = %d",
		liveHash, version)); err != nil {
		return fmt.Errorf("content_hash re-stamp UPDATE for migration %d: %w", version, err)
	}
	fmt.Printf("[migrate]   ⟳ Intentionally fixing broken (immutable) migration %d: re-stamped content_hash %s → %s\n",
		version, shortHash(storedHash), shortHash(liveHash))
	return nil
}

// eagerContentHashCheck verifies that every tracked migration's stored
// content_hash matches the live file's sha256. On mismatch, branches:
//   - migration version IS in a released tag → immutability violation
//     (hard fail; no override). The error names the tag and tells the
//     operator to create a new migration.
//   - migration version NOT in any released tag → recoverable WIP edit.
//     Error tells the operator to run `./sb migrate redo <version>`.
//
// Skips files that don't exist at HEAD (likely deleted via git revert);
// not the immutability check's concern.
//
// Skips silently when the content_hash column doesn't exist (legacy DB
// upgrading through this RC's column-add migration; the column will be
// added during the apply pass that follows).
//
// NOT NULL constraint on content_hash means every row carries a hash
// post-column-add. The check iterates all rows; no `WHERE IS NOT NULL`
// filter (silent skips violate fail-fast). If a NULL ever surfaces here
// despite the constraint, that's a genuine inconsistency and the check
// fails loudly.
func eagerContentHashCheck(projDir string) error {
	exists, err := contentHashColumnExists(projDir)
	if err != nil {
		return err
	}
	if !exists {
		return nil
	}

	// STATBUS-102: how a content_hash MISMATCH is handled is decided by the
	// deployment CHANNEL (migrationChannelClass), not a per-version sanctioned
	// list — release blesses (re-stamp, trusting the cut gate), edge re-runs,
	// localDev errors for a human. maxVersion gates edge's auto-redo to the
	// latest-applied migration (Redo is latest-only; deeper is a King-flag).
	//
	// BY DESIGN the release cut is the ONLY bless — the full principle lives on
	// release.IntentionallyFixBrokenImmutableMigrationEnvVar (immutability.go).
	// Read it before changing ANY branch below. In particular: never add a
	// declaration file or sanctioned list (retired side channel), and trust is
	// content-level — gate-vetted bytes may be re-stamped wherever a box got
	// them (STATBUS-166, King-approved).
	channel := migrationChannelClass(projDir)
	// (The MAX(version) query that stood here went with the edge arm: it existed
	// solely to answer "is this mismatch the LATEST applied migration?", which
	// only the edge auto-redo asked. No branch reads it now, so the round-trip
	// is removed rather than left running for nobody.)

	rowsOut, err := runPsql(projDir,
		"SELECT version || '|' || COALESCE(content_hash, '<NULL>') FROM db.migration ORDER BY version",
		"-t", "-A")
	if err != nil {
		return fmt.Errorf("query content_hash rows: %w", err)
	}

	for _, line := range strings.Split(strings.TrimSpace(rowsOut), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "|", 2)
		if len(parts) != 2 {
			continue
		}
		version, parseErr := strconv.ParseInt(parts[0], 10, 64)
		if parseErr != nil {
			continue
		}
		storedHash := strings.TrimSpace(parts[1])

		if storedHash == "<NULL>" {
			// Should be impossible — NOT NULL constraint forbids it.
			// If we ever see it, the constraint was bypassed (manual
			// SQL, schema desync). Fail loudly.
			return fmt.Errorf("invariant violated: db.migration.content_hash is NULL for version %d "+
				"despite NOT NULL constraint. Schema desync; investigate manually", version)
		}

		filePath, fileErr := findUpFile(projDir, version)
		if fileErr != nil {
			// File missing at HEAD (git revert?). Out of scope for this
			// check; let the pending-set logic handle reconciliation.
			continue
		}
		liveHash, hashErr := sha256File(filePath)
		if hashErr != nil {
			return fmt.Errorf("hash %s: %w", filePath, hashErr)
		}
		if liveHash == storedHash {
			continue
		}

		// MISMATCH for version N — how to handle it is decided by the channel.
		switch channel {
		case channelSeedBuild:
			// STATBUS-116 Part C: the hermetic seed-builder has no .git, so it must
			// NEVER reach the released-tag git probe below. A mismatch here means the
			// RESTORED prior seed's ledger disagrees with the on-disk files → it is
			// stale → return a typed error the seed-build caller catches to fall back
			// to a FULL rebuild. No git, no bless, no redo in-stage.
			return &ErrStaleRestoredMigration{Version: version, StoredHash: storedHash, LiveHash: liveHash}
		case channelRelease:
			// BLESS: the cut gate already vetted every modified released migration as an
			// env-var-declared sanctioned broken-fix (STATBUS_INTENTIONALLY_FIX_BROKEN_IMMUTABLE_MIGRATION),
			// so a mismatch here is a sanctioned applied broken-fix → re-stamp content_hash,
			// no re-run. We TRUST the cut gate (King's "trust the gate, no runtime checkers"):
			// NO released-tag provenance re-check — a `git rev-parse <tag>:<path>` probe is
			// unreliable on the shallow `git clone --depth 1` real boxes use (install.go:929;
			// the tag's tree can be absent → it would FALSELY refuse a legit bless), and it
			// is redundant with the cut gate that already gated the change.
			if err := restampVettedMigration(projDir, version, storedHash, liveHash); err != nil {
				return err
			}
			continue
		// EDGE IS RETIRED (King ruled 2026-08-19). The channelEdge arm stood here
		// and is deleted with the channel itself. What it did: STATBUS-166
		// content-level recognition — an edge box applied ungated master commits, so
		// a content_hash mismatch might be bytes a cut release had already blessed
		// arriving via master ahead of this box's ledger; if some release carried
		// exactly those bytes it re-stamped, otherwise it auto-redid the latest
		// migration (data loss accepted on an always-latest box).
		//
		// NOTHING IS LOST BY REMOVING IT, and that is worth stating rather than
		// assuming. The case it healed was dev's gate blocking every deploy while dev
		// tracked master; dev now follows the prerelease channel, so it classifies
		// channelRelease and the bless above covers the same mismatch — by trusting
		// the cut gate directly, which is the stronger form of the same trust.
		//
		// A box that still carries UPGRADE_CHANNEL=edge in a stale .env now
		// classifies channelLocalDev and lands in the default arm below: no
		// auto-redo, no auto-bless, human guidance. That is the SAFE direction for
		// an unrecognised channel, and it is the whole reason the classifier's
		// default is localDev rather than release.
		default:
			// localDev (UPGRADE_CHANNEL=local) or an uncertain channel:
			// a human is present — never auto-mutate. Released → immutability
			// violation; WIP → redo guidance.
			if err := ReleaseProbe.check(); err != nil {
				return err
			}
			releasedTag, relErr := ReleaseProbe.MigrationInReleasedTag(projDir, version)
			if relErr != nil {
				return fmt.Errorf("released-tag detection for migration %d: %w", version, relErr)
			}
			if releasedTag != "" {
				// STATBUS-156: a mismatch on a CLEAN file cannot be a live human
				// edit — the current on-disk bytes already match what's committed.
				// That means this box's cached ledger (e.g. a restored prior seed)
				// predates a legitimately merged retroactive fix to this migration,
				// not an in-progress edit. Same recovery shape as channelSeedBuild's
				// stale-restored-prior case: the caller falls back to a full
				// rebuild instead of refusing. On a genuine live edit (dirty), or
				// if dirtiness can't be determined, fall through unchanged to the
				// hard refusal below — never silently downgrade an uncertain case.
				dirty, dirtyErr := ReleaseProbe.FileIsDirty(projDir, "migrations/"+filepath.Base(filePath))
				if dirtyErr == nil && !dirty {
					return &ErrStaleRestoredMigration{Version: version, StoredHash: storedHash, LiveHash: liveHash}
				}
				return fmt.Errorf(
					"immutability violation: migration %d (%s) is in release %s and its file bytes have changed since apply.\n"+
						"  Migration files in released tags must not be edited; create a new migration instead:\n"+
						"    ./sb migrate new --description \"fix_<description>\"\n"+
						"  Then revert the modification to the original file:\n"+
						"    git checkout %s -- migrations/%s",
					version, filepath.Base(filePath), releasedTag,
					releasedTag, filepath.Base(filePath))
			}
			target, dbName := currentMigrationTarget(projDir)
			var fixCmd string
			switch target {
			case "dev":
				fixCmd = fmt.Sprintf("./sb migrate redo %d --target dev --confirm", version)
			case "seed":
				fixCmd = fmt.Sprintf("./sb migrate redo %d", version)
			default:
				fixCmd = fmt.Sprintf("./sb migrate redo %d --target {dev --confirm | seed}", version)
			}
			return fmt.Errorf(
				"migration %d (%s) content has changed since apply to %s (WIP edit).\n"+
					"  Fix: %s\n"+
					"  This re-runs the migration's down + up against %s and re-stamps content_hash",
				version, filepath.Base(filePath), dbName, fixCmd, dbName)
		}
	}
	return nil
}

// currentMigrationTarget infers the {dev,seed} target plus the actual
// PostgreSQL database name from the current process environment. Used by
// the eager content-hash check to emit a guide that names the affected DB
// and the exact redo command for that target — operators never have to
// guess which database is stale or which flags to pass.
//
// PGDATABASE is set by the caller (the cobra migrate up/redo command)
// after ResolveTargetDB; reading it back identifies the live target.
// Returns ("unknown", dbName) when PGDATABASE doesn't match either
// POSTGRES_APP_DB or POSTGRES_SEED_DB — a defensive fallback that
// shouldn't fire in normal use.
func currentMigrationTarget(projDir string) (target, dbName string) {
	dbName = os.Getenv("PGDATABASE")
	if dbName == "" {
		return "unknown", ""
	}
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "unknown", dbName
	}
	if v, ok := f.Get("POSTGRES_SEED_DB"); ok && v == dbName {
		return "seed", dbName
	}
	if v, ok := f.Get("POSTGRES_APP_DB"); ok && v == dbName {
		return "dev", dbName
	}
	return "unknown", dbName
}

// migrationChannel classifies the deployment for content_hash MISMATCH handling
// (STATBUS-102 channel-bless: replaces the per-version sanctioned list).
type migrationChannel int

const (
	// THE ZERO VALUE MUST REMAIN THE CONSERVATIVE CLASSIFICATION.
	//
	// channelLocalDev is first, so it is what an uninitialised migrationChannel
	// means. That is not cosmetic: localDev REFUSES and asks a human, while
	// channelRelease RE-STAMPS a changed migration on the strength of the cut
	// gate. Any path that ends up with a zero value — a var declared and not
	// assigned, a struct field never set, a map miss — therefore fails safe.
	//
	// Reorder this block so channelRelease sits first and an uninitialised value
	// silently means TRUST THE BLESS, on a real box, arrived at by a change that
	// looks like tidying. TestZeroValueIsTheConservativeClassification pins it.
	channelLocalDev migrationChannel = iota
	channelRelease
	// channelSeedBuild — the hermetic seed-builder stage (UPGRADE_CHANNEL=seed-build).
	// It has NO .git, so it must NEVER reach the released-tag git probe. A
	// content_hash mismatch on a restored prior there means the restored seed is
	// stale → the caller (sb db seed build) falls back to a FULL rebuild
	// (STATBUS-116 Part C).
	channelSeedBuild
)

// migrationChannelClass reads UPGRADE_CHANNEL from .env (always written by
// config.go; read here via dotenv.Load, same pattern as currentMigrationTarget)
// and classifies the box for content_hash MISMATCH handling. The decision
// depends ONLY on the upgrade axis (UPGRADE_CHANNEL), never on the front-door
// axis (CADDY_DEPLOYMENT_MODE) — deployment mode touches the web front door, not
// the upgrade logic. config.go defaults UPGRADE_CHANNEL by deployment mode at
// config time (development → "local", non-development → "stable"), so a
// developer's box classifies localDev via its channel value, not via a mode read
// here. This makes test == production for the upgrade logic: an arc can exercise
// the release-bless by setting UPGRADE_CHANNEL=stable on a development-mode box.
//
//  1. UPGRADE_CHANNEL ∈ {"stable","prerelease"} → release.
//  2. else (UPGRADE_CHANNEL == "local", unset, unrecognized, or unreadable .env)
//     → localDev. The SAFE default: never auto-bless or auto-redo when the
//     channel is uncertain — stop for a human. On a properly-configured box this
//     fires only for the local-dev channel (config.go always writes a value).
func migrationChannelClass(projDir string) migrationChannel {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return channelLocalDev
	}
	if ch, ok := f.Get("UPGRADE_CHANNEL"); ok {
		switch ch {
		case "stable", "prerelease":
			return channelRelease
		case "seed-build":
			return channelSeedBuild
		}
	}
	return channelLocalDev
}

// Redo re-runs a migration's down + up cycle and re-stamps the tracking
// row. The principled use case is recovering from a WIP edit to an
// already-applied migration: the operator edits up.sql, the next
// migrate up errors with "Run: ./sb migrate redo <version>", and this
// command does the work.
//
// Constraints (enforced; clear errors on violation):
//   - target ∈ {"dev", "seed"}; default "seed".
//   - target=="seed" requires POSTGRES_SEED_DB configured (introduced
//     in commit 3 of the seed feature). Until then this branch errors.
//   - target=="dev" requires confirm=true — destructive on dev DBs
//     with custom data.
//   - Restricted to LATEST applied version only. Intermediate redos
//     leave dependent migrations' effects orphaned over a reverted
//     base. Cascade semantics deferred until needed.
func Redo(projDir string, version int64, target string, confirm bool, targetExplicit bool, verbose bool) error {
	if target == "" {
		target = "seed"
	}
	// Dev requires --confirm; check that BEFORE asking for the DB
	// name so the user gets the safety message even if .env isn't
	// loadable for some reason.
	if target == "dev" && !confirm {
		return fmt.Errorf("./sb migrate redo --target dev requires --confirm.\n" +
			"  Redo runs the migration's down.sql which is destructive on a dev DB with custom data.\n" +
			"  Default --target seed is safe (build-time DB; disposable)")
	}
	dbName, err := ResolveTargetDB(projDir, target)
	if err != nil {
		return err
	}

	// STATBUS-150: redo ALSO honors an explicit --target over a divergent
	// inherited PGDATABASE/POSTGRES_APP_DB (targetExplicit == cmd.Flags().
	// Changed("target")). Redo registers --target too (cmd/migrate.go), so
	// without this it would reproduce the same broken advertised-remedy
	// asymmetry: `migrate redo --target dev --confirm` under a divergent
	// inherited PGDATABASE refused by a message telling the operator to pass
	// the --target they just passed. flag.Changed is default-agnostic, so
	// redo's "seed" default needs no special handling.
	restore, err := OverrideTargetDB(dbName, target, targetExplicit)
	if err != nil {
		return err
	}
	defer restore()

	ctx := context.Background()
	lockConn, err := acquireAdvisoryLock(ctx, projDir)
	if err != nil {
		return err
	}
	defer func() { _ = lockConn.Close(context.Background()) }()

	applied, err := listAppliedVersions(projDir)
	if err != nil {
		return err
	}
	if !applied[version] {
		return fmt.Errorf("./sb migrate redo: version %d is not applied to %s", version, dbName)
	}
	var latest int64
	for v := range applied {
		if v > latest {
			latest = v
		}
	}
	if version != latest {
		return fmt.Errorf("./sb migrate redo only supports the latest applied migration (currently %d in %s).\n"+
			"  To revisit older migrations, manually migrate down past it then back up",
			latest, dbName)
	}

	upPath, err := findUpFile(projDir, version)
	if err != nil {
		return err
	}
	downPath, err := findDownFile(projDir, version)
	if err != nil {
		return err
	}
	mf, err := parseMigrationFile(upPath)
	if err != nil {
		return err
	}

	if verbose {
		fmt.Printf("./sb migrate redo: target=%s db=%s version=%d\n", target, dbName, version)
		fmt.Printf("Running down: %s\n", filepath.Base(downPath))
	}
	if out, err := runPsqlFile(projDir, downPath); err != nil {
		return fmt.Errorf("redo %d: down failed: %w\n%s", version, err, out)
	}

	if _, err := runPsql(projDir, fmt.Sprintf("DELETE FROM db.migration WHERE version = %d", version)); err != nil {
		return fmt.Errorf("redo %d: delete tracking row: %w", version, err)
	}

	if verbose {
		fmt.Printf("Running up:   %s\n", filepath.Base(upPath))
	}
	start := time.Now()
	if out, err := runPsqlFile(projDir, upPath); err != nil {
		return fmt.Errorf("redo %d: up failed: %w\n%s", version, err, out)
	}
	durationMs := time.Since(start).Milliseconds()

	// Re-INSERT tracking row WITH the freshly-computed content_hash.
	// NOT NULL constraint requires it. The Redo command always runs
	// against a target where the column exists (Redo is gated on the
	// content_hash migration having already applied — by the time
	// Redo can be invoked at all, the column must already exist
	// because Redo's `--target seed` requires POSTGRES_SEED_DB which
	// arrives with commit 3, and `--target dev --confirm` against a
	// pre-content_hash-column DB would no-op the content_hash column
	// existence check, but the INSERT shape still works because we
	// branch on column existence below).
	hash, hashErr := sha256File(upPath)
	if hashErr != nil {
		return fmt.Errorf("redo %d: hash up file: %w", version, hashErr)
	}

	hasContentHash, err := contentHashColumnExists(projDir)
	if err != nil {
		return fmt.Errorf("redo %d: probe content_hash column: %w", version, err)
	}
	if hasContentHash {
		recordSQL := `INSERT INTO db.migration (version, filename, description, duration_ms, content_hash) VALUES (:version, :'filename', :'description', :duration_ms, :'content_hash')`
		if _, err := runPsql(projDir, recordSQL,
			"-v", fmt.Sprintf("version=%d", version),
			"-v", "filename="+filepath.Base(upPath),
			"-v", "description="+mf.Description,
			"-v", fmt.Sprintf("duration_ms=%d", durationMs),
			"-v", "content_hash="+hash,
		); err != nil {
			return fmt.Errorf("redo %d: re-record tracking row: %w", version, err)
		}
	} else {
		// Pre-content_hash-column DB. Redo can still run for legacy
		// recovery use-cases; INSERT without the column.
		recordSQL := `INSERT INTO db.migration (version, filename, description, duration_ms) VALUES (:version, :'filename', :'description', :duration_ms)`
		if _, err := runPsql(projDir, recordSQL,
			"-v", fmt.Sprintf("version=%d", version),
			"-v", "filename="+filepath.Base(upPath),
			"-v", "description="+mf.Description,
			"-v", fmt.Sprintf("duration_ms=%d", durationMs),
		); err != nil {
			return fmt.Errorf("redo %d: re-record tracking row: %w", version, err)
		}
	}

	fmt.Printf("Migration %d redone against %s\n", version, dbName)
	return nil
}
