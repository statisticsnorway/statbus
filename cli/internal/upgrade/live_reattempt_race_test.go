//go:build livedb

package upgrade

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// TestRestoreReattemptSecondActorCannotRestoreAgain reproduces
// SOL review 347 finding 1 with two Service instances. Actor A completes the
// real restore reattempt and a post-A write lands. Actor B then arrives with the
// stale row classification the install detector returned before A ran. Git and Docker
// are PATH-shimmed, while the row, transaction/advisory locks, marker/flock,
// pending transition, and terminal finalizer use the real local database/files.
//
// go test -tags livedb -count=1 ./internal/upgrade ./internal/install
func TestRestoreReattemptSecondActorCannotRestoreAgain(t *testing.T) {
	projDir := findProjDir(t)
	for _, path := range []string{flagFilePath(projDir), filepath.Join(projDir, "sb.old"), maintenanceFlagHostPath()} {
		if _, err := os.Stat(path); err == nil {
			t.Fatalf("%s exists; refusing to run beside a live upgrade", path)
		}
	}

	shimDir := t.TempDir()
	dockerLog := filepath.Join(shimDir, "docker.log")
	stdinLog := filepath.Join(shimDir, "docker.stdin")
	if err := os.WriteFile(filepath.Join(shimDir, "docker"), []byte(`#!/bin/sh
printf '%s\n' "$*" >> "$STATBUS_TEST_DOCKER_LOG"
if [ "$*" = 'compose exec -T db psql -X -q -A -t -F | -v ON_ERROR_STOP=1 -U postgres -d postgres' ]; then
  cat >> "$STATBUS_TEST_DOCKER_STDIN"
fi
case "$*" in
  *"run --rm"*"rsync"*)
    if [ -f "$STATBUS_TEST_FLOOR_REWIND_ARM" ]; then
      rm -f "$STATBUS_TEST_FLOOR_REWIND_ARM"
      eval "$("$STATBUS_TEST_TARGET_SB" config show --postgres)"
      psql -v ON_ERROR_STOP=1 < "$STATBUS_TEST_FLOOR_DOWN"
      psql -v ON_ERROR_STOP=1 -c 'DELETE FROM db.migration WHERE version = 20260907120000'
    fi
    echo "shim: $*"; exit 0 ;;
  *"compose exec db pg_isready"*|*"compose exec"*"pg_isready"*) echo "accepting connections"; exit 0 ;;
	  *"compose ps"*) echo '[{"Service":"proxy"}]'; exit 0 ;;
  *) echo "shim: $*"; exit 0 ;;
esac
`), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(shimDir, "rsync"), []byte(`#!/bin/sh
set -eu
if [ -f "$STATBUS_TEST_FLOOR_REWIND_ARM" ]; then
  rm -f "$STATBUS_TEST_FLOOR_REWIND_ARM"
  eval "$("$STATBUS_TEST_TARGET_SB" config show --postgres)"
  psql -v ON_ERROR_STOP=1 < "$STATBUS_TEST_FLOOR_DOWN"
  psql -v ON_ERROR_STOP=1 -c 'DELETE FROM db.migration WHERE version = 20260907120000'
fi
printf 'shim rsync: %s\n' "$*"
exit 0
`), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", shimDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("STATBUS_TEST_DOCKER_LOG", dockerLog)
	t.Setenv("STATBUS_TEST_DOCKER_STDIN", stdinLog)
	t.Setenv("STATBUS_TEST_TARGET_SB", liveSBPath(t))
	t.Setenv("STATBUS_TEST_FLOOR_DOWN", filepath.Join(projDir, "migrations", "20260907120000_statbus_347_rollback_finish_pending_column.down.sql"))
	floorRewindArm := filepath.Join(shimDir, "floor-rewind.arm")
	if err := os.WriteFile(floorRewindArm, []byte("armed\n"), 0o600); err != nil {
		t.Fatalf("arm pre-floor volume fixture rewind: %v", err)
	}
	t.Setenv("STATBUS_TEST_FLOOR_REWIND_ARM", floorRewindArm)
	// Phase 3 requires the restored source binary explicitly for config generate,
	// while the target ./sb remains recovery authority until cleanup commits.
	// Preserve the real development binary because the final publish deliberately
	// replaces it with this source fixture.
	sbPath := filepath.Join(projDir, "sb")
	sbBytes, err := os.ReadFile(sbPath)
	if err != nil {
		t.Fatalf("read target sb fixture: %v", err)
	}
	sbInfo, err := os.Stat(sbPath)
	if err != nil {
		t.Fatalf("stat target sb fixture: %v", err)
	}
	if err := os.WriteFile(filepath.Join(projDir, "sb.old"), []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatalf("write source sb fixture: %v", err)
	}
	t.Cleanup(func() {
		if err := os.WriteFile(sbPath, sbBytes, sbInfo.Mode().Perm()); err != nil {
			t.Errorf("restore target sb after source publish fixture: %v", err)
		}
		_ = os.Remove(filepath.Join(projDir, "sb.old"))
	})

	keepStateLogCaptureAcrossFloorRoundTrip(t, projDir)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	control := NewService(projDir, false, "test", "")
	if err := control.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("control LoadConfigAndConnect: %v", err)
	}
	t.Cleanup(control.Close)

	backupPath := t.TempDir()
	const sha = "3470000000000000000000000000000000000081"
	sourceCommitBytes, err := exec.Command("git", "-C", projDir, "rev-parse", "HEAD").Output()
	if err != nil {
		t.Fatalf("resolve scratch source commit: %v", err)
	}
	sourceCommit := strings.TrimSpace(string(sourceCommitBytes))
	if output, err := exec.Command("git", "-C", projDir, "tag", "-f", "pre-upgrade", sourceCommit).CombinedOutput(); err != nil {
		t.Fatalf("create scratch pre-upgrade source ref: %v: %s", err, output)
	}
	var id int64
	if err := control.queryConn.QueryRow(ctx, `
		INSERT INTO public.upgrade (commit_sha, committed_at, commit_tags, release_status, summary, state,
		                            scheduled_at, started_at, error, backup_path, log_relative_file_path, from_commit_version)
		VALUES ($1, now() - interval '2 days', '{}', 'commit', 'live restore reattempt race probe', 'failed',
		        now() - interval '1 hour', now() - interval '59 minutes', $2, $3, 'live-reattempt-race-probe.log', $4)
		RETURNING id`, sha, string(ErrRollbackDBRestore)+": live reattempt race probe", backupPath, sourceCommit).Scan(&id); err != nil {
		t.Fatalf("insert failed row: %v", err)
	}
	t.Cleanup(func() {
		cleanupCtx, cleanupCancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cleanupCancel()
		_ = os.Remove(flagFilePath(projDir))
		_ = os.Remove(maintenanceFlagHostPath())
		_, _ = control.liftReadOnlyWindow("live reattempt race cleanup")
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

	actorA := NewService(projDir, false, "test", "")
	actorA.startSourceApplicationStackForTest = func(context.Context, *ProgressLog) error { return nil }
	if err := actorA.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("actor A LoadConfigAndConnect: %v", err)
	}
	if err := actorA.ReattemptRestore(ctx, id); err != nil {
		actorA.Close()
		t.Fatalf("actor A reattempt: %v", err)
	}
	// restoreAndFinalize reconnects and acquires the daemon advisory lock on
	// actor A's session. Closing it models the completed first install process.
	actorA.Close()

	var state string
	if err := control.queryConn.QueryRow(ctx, "SELECT state::text FROM public.upgrade WHERE id = $1", id).Scan(&state); err != nil {
		t.Fatalf("read actor A terminal state: %v", err)
	}
	if state != "rolled_back" {
		t.Fatalf("actor A state = %q, want rolled_back", state)
	}
	if _, err := control.queryConn.Exec(ctx, "UPDATE public.upgrade SET summary = summary || ' / post-A write' WHERE id = $1", id); err != nil {
		t.Fatalf("post-A write was not accepted: %v", err)
	}
	if err := os.WriteFile(dockerLog, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(stdinLog, nil, 0o644); err != nil {
		t.Fatal(err)
	}

	actorB := NewService(projDir, false, "test", "")
	if err := actorB.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("actor B LoadConfigAndConnect: %v", err)
	}
	reattemptErr := actorB.ReattemptRestore(ctx, id)
	actorB.Close()
	if reattemptErr == nil || !strings.Contains(reattemptErr.Error(), "no longer re-attemptable") {
		t.Fatalf("delayed actor B did not refuse stale row authorization: %v", reattemptErr)
	}
	if err := checkVerifierDockerCall(projDir, dockerLog, stdinLog); err != nil {
		t.Fatalf("delayed actor B touched Docker beyond its exact read-only password probe: %v", err)
	}
	if _, err := os.Stat(flagFilePath(projDir)); !os.IsNotExist(err) {
		t.Fatalf("delayed actor B left or replaced the replay marker: %v", err)
	}
	var summary string
	if err := control.queryConn.QueryRow(ctx, "SELECT summary FROM public.upgrade WHERE id = $1", id).Scan(&summary); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(summary, "post-A write") {
		t.Fatalf("post-A write was lost: %q", summary)
	}
	proveWriteRejected(t, projDir, dockerLog, stdinLog, shimDir)
}
