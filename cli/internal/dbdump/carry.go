package dbdump

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/statisticsnorway/statbus/cli/internal/compose"
)

// ServerStateTables are the tables that record the server rather than the
// statistical data: the upgrade lifecycle (public.upgrade and its state log)
// and the server's own settings and install records (public.system_info). A
// --recreate upgrade deletes and recreates the database, so it carries these
// tables across: the upgrader resumes and completes its own row from them
// (mwrsva: without them the row was gone and the upgrader restarted until
// systemd gave up). public.upgrade_retention_caps is migration-seeded policy,
// recreated by the migrations themselves, and is not carried.
var ServerStateTables = []string{"public.upgrade", "public.upgrade_state_log", "public.system_info"}

// CarryPath is the file that holds the server state of upgrade id across its
// recreate. One file per upgrade, so a resumed recreate reuses the copy taken
// before the first delete rather than copying the already-recreated database.
func CarryPath(projDir string, upgradeID int) string {
	return filepath.Join(projDir, "tmp", fmt.Sprintf("recreate-carry-%d.sql", upgradeID))
}

// CopyOutServerState writes ServerStateTables' rows (pg_dump --data-only) to
// CarryPath, atomically. An existing non-empty file is kept: it is the copy
// taken before an earlier attempt at the same recreate deleted the database.
func CopyOutServerState(projDir string, upgradeID int) (string, error) {
	path := CarryPath(projDir, upgradeID)
	if info, err := os.Stat(path); err == nil && info.Size() > 0 {
		return path, nil
	}
	dbName, err := loadDbName(projDir)
	if err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return "", fmt.Errorf("create %s: %w", filepath.Dir(path), err)
	}
	args := []string{"exec", "-T", "db", "pg_dump", "--data-only", "--no-owner", "-U", "postgres"}
	for _, t := range ServerStateTables {
		args = append(args, "--table="+t)
	}
	args = append(args, dbName)
	return path, writeAtomic(path, func(w io.Writer) error {
		c, err := compose.CommandContext(context.Background(), projDir, args...)
		if err != nil {
			return fmt.Errorf("construct pg_dump command: %w", err)
		}
		var stderr bytes.Buffer
		c.Stdout = w
		c.Stderr = &stderr
		if err := c.Run(); err != nil {
			return fmt.Errorf("pg_dump of %s failed: %w: %s", strings.Join(ServerStateTables, ", "), err, strings.TrimSpace(stderr.String()))
		}
		return nil
	})
}

// RestoreServerState puts the copy at path back into the recreated database,
// in one transaction: the upgrade tables are replaced, system_info is merged.
// Triggers are off for the
// load (session_replication_role = replica): the rows are history being put
// back, not new transitions, so the lifecycle guards and the state-log capture
// must not judge or duplicate them. On success the carry file is removed.
func RestoreServerState(projDir, path string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return fmt.Errorf("read %s: %w", path, err)
	}
	dbName, err := loadDbName(projDir)
	if err != nil {
		return err
	}
	var sql bytes.Buffer
	sql.WriteString("BEGIN;\nSET LOCAL session_replication_role = replica;\n")
	sql.WriteString("TRUNCATE public.upgrade, public.upgrade_state_log;\n")
	// system_info merges by key: the carried server values win, and keys the
	// new version's migrations added keep their seeded values.
	sql.WriteString("CREATE TEMP TABLE carry_system_info (LIKE public.system_info) ON COMMIT DROP;\n")
	sql.WriteString(strings.Replace(string(data), "COPY public.system_info (", "COPY carry_system_info (", 1))
	sql.WriteString("\nINSERT INTO public.system_info SELECT * FROM carry_system_info ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = EXCLUDED.updated_at;\n")
	sql.WriteString("COMMIT;\n")
	c, err := compose.CommandContext(context.Background(), projDir, "exec", "-T", "db",
		"psql", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", dbName)
	if err != nil {
		return fmt.Errorf("construct psql command: %w", err)
	}
	var out bytes.Buffer
	c.Stdin = &sql
	c.Stdout = &out
	c.Stderr = &out
	if err := c.Run(); err != nil {
		return fmt.Errorf("restore %s from %s failed: %w: %s", strings.Join(ServerStateTables, ", "), path, err, strings.TrimSpace(out.String()))
	}
	return os.Remove(path)
}
