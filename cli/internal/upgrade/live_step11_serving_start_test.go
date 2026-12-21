//go:build livedb

package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// applyNewSbUpgrading, past its real reconnect, backup-path write and client
// quiesce on the live database, starts the serving tier at the checkout's
// version without building (service.go:11527). Docker and ./sb are shimmed:
// the shim leaves the live database container as it is, migrations are a
// no-op, and the serving-tier start fails, which ends the flow there as a
// forward retry (the binary is at the row's target).
//
// go test -tags livedb -count=1 ./internal/upgrade
func TestApplyNewSbUpgradingStartsServingTierAfterMigrations(t *testing.T) {
	projDir := findProjDir(t)
	for _, path := range []string{flagFilePath(projDir), filepath.Join(projDir, "sb.old"), maintenanceFlagHostPath(projDir)} {
		if _, err := os.Stat(path); err == nil {
			t.Fatalf("%s exists; refusing to run beside a live upgrade", path)
		}
	}

	shimDir := t.TempDir()
	dockerLog := filepath.Join(shimDir, "docker.log")
	if err := os.WriteFile(filepath.Join(shimDir, "docker"), []byte(`#!/bin/sh
printf '%s\n' "$*" >> "$STATBUS_TEST_DOCKER_LOG"
case "$*" in
  "compose up -d --no-build app worker rest proxy"*) echo "synthetic serving start failure" >&2; exit 1 ;;
  "compose exec db pg_isready"*) echo "accepting connections" ;;
esac
exit 0
`), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", shimDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("STATBUS_TEST_DOCKER_LOG", dockerLog)

	// config generate and migrate up run the checkout's ./sb; a stand-in that
	// reports no pending migrations (the count applyNewSbUpgrading reads from
	// migrate up) replaces it, and the fixture's binary is put back afterwards.
	sbPath := filepath.Join(projDir, "sb")
	sbBytes, err := os.ReadFile(sbPath)
	if err != nil {
		t.Fatalf("read sb: %v", err)
	}
	sbInfo, err := os.Stat(sbPath)
	if err != nil {
		t.Fatalf("stat sb: %v", err)
	}
	if err := os.WriteFile(sbPath, []byte("#!/bin/sh\ncase \"$*\" in 'migrate up --verbose') echo STATBUS_MIGRATE_PENDING_COUNT=0;; esac\nexit 0\n"), 0o755); err != nil {
		t.Fatalf("write sb shim: %v", err)
	}
	t.Cleanup(func() {
		if err := os.WriteFile(sbPath, sbBytes, sbInfo.Mode().Perm()); err != nil {
			t.Errorf("restore sb: %v", err)
		}
	})

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	control := NewService(projDir, false, "test", "")
	if err := control.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("control LoadConfigAndConnect: %v", err)
	}
	t.Cleanup(control.Close)

	const sha = "3470000000000000000000000000000000011527"
	var id int64
	if err := control.queryConn.QueryRow(ctx, `
		INSERT INTO public.upgrade (commit_sha, committed_at, commit_tags, release_status, summary, state,
		                            scheduled_at, started_at, error, log_relative_file_path)
		VALUES ($1, now() - interval '2 days', '{}', 'commit', 'live step-11 serving start probe', 'failed',
		        now() - interval '1 hour', now() - interval '59 minutes', 'live step-11 serving start probe',
		        'live-step11-probe.log')
		RETURNING id`, sha).Scan(&id); err != nil {
		t.Fatalf("insert row: %v", err)
	}
	t.Cleanup(func() {
		cleanupCtx, cleanupCancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cleanupCancel()
		_ = os.Remove(flagFilePath(projDir))
		if _, err := control.queryConn.Exec(cleanupCtx, "DELETE FROM public.upgrade_state_log WHERE upgrade_id = $1", id); err != nil {
			t.Errorf("cleanup state log: %v", err)
		}
		if _, err := control.queryConn.Exec(cleanupCtx, "DELETE FROM public.upgrade WHERE id = $1", id); err != nil {
			t.Errorf("cleanup row: %v", err)
		}
		matches, _ := filepath.Glob(filepath.Join(projDir, "tmp", "upgrade-logs", strconv.FormatInt(id, 10)+"-*"))
		for _, match := range matches {
			_ = os.RemoveAll(match)
		}
	})

	d := NewService(projDir, false, "test", sha)
	if err := d.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("LoadConfigAndConnect: %v", err)
	}
	defer d.Close()
	applyErr := d.applyNewSbUpgrading(ctx, int(id), sha, "rc.test", "", "", false, nil)
	if applyErr == nil || !strings.Contains(applyErr.Error(), "docker compose up -d app worker rest proxy") {
		t.Fatalf("applyNewSbUpgrading error = %v, want the serving-tier start failure", applyErr)
	}
	data, err := os.ReadFile(dockerLog)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimRight(string(data), "\n"), "\n")
	requireDockerLinesInOrder(t, lines, "compose up -d --no-build db")
	requireDockerLinesInOrder(t, lines, "compose up -d --no-build app worker rest proxy")
}
