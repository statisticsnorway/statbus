//go:build livedb

package cmd

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
	"github.com/statisticsnorway/statbus/cli/internal/install"
	"github.com/statisticsnorway/statbus/cli/internal/livedbtest"
	"github.com/statisticsnorway/statbus/cli/internal/testgit"
)

// ck1crs: ./sb install repairs a server offline without running the scheduled
// recreate of the version it installs. The real runInstall completion must
// leave that row completed (the version is installed) with recreate cleared,
// and the state log must show scheduled -> completed by ./sb install, never
// in_progress.
func TestCk1crsInstallOverUnrunSameShaRecreate(t *testing.T) {
	root := livedbtest.ProjectDir()
	if root == "" {
		t.Fatal("explicit owned fixture required")
	}
	conn, err := connectInstallDB(root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close(context.Background()) })
	ctx := context.Background()
	var database string
	if err := conn.QueryRow(ctx, "SELECT current_database()").Scan(&database); err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(database, "statbus_livedb_") {
		t.Fatalf("refuse non-owned database %q", database)
	}
	dir := withRunInstallDetectionHooks(t)
	version = "v2026.12.2-rc.02"
	git := func(args ...string) string {
		t.Helper()
		cmd := exec.Command("git", testgit.Args(args...)...)
		cmd.Dir, cmd.Env = dir, testgit.Env()
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	if err := os.Remove(filepath.Join(dir, ".git")); err != nil {
		t.Fatal(err)
	}
	git("init", "-q", "-b", "main")
	git("config", "commit.gpgsign", "false")
	git("commit", "--allow-empty", "-qm", "ck1crs installed candidate")
	sha := git("rev-parse", "HEAD")
	env, err := dotenv.Load(filepath.Join(root, ".env"))
	if err != nil {
		t.Fatal(err)
	}
	env.Set("UPGRADE_CALLBACK", "")
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte(env.String()), 0600); err != nil {
		t.Fatal(err)
	}
	restoreGeneratedSettings = func(string) error { return nil }
	// The offline repair path: dispatch found the scheduled upgrade could not
	// run and fell through to the step table (install_upgrade.go).
	detectInstallState = func(string, string) (install.State, *install.Detail, error) {
		return install.StateNothingScheduled, &install.Detail{}, nil
	}
	runInstallStepTableTestHook = func() error { return nil }
	var id int
	if err := conn.QueryRow(ctx, `INSERT INTO public.upgrade(commit_sha,committed_at,commit_tags,commit_version,summary,release_status,state,scheduled_at,recreate)
		VALUES($1,now(),'{v2026.12.2-rc.02}','v2026.12.2-rc.02','ck1crs scheduled recreate','prerelease','scheduled',now(),true) RETURNING id`, sha).Scan(&id); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, e := conn.Exec(ctx, "DELETE FROM public.upgrade_state_log WHERE upgrade_id=$1", id); e != nil {
			t.Error(e)
		}
		if _, e := conn.Exec(ctx, "DELETE FROM public.upgrade WHERE id=$1", id); e != nil {
			t.Error(e)
		}
	})
	if err := runInstall(); err != nil {
		t.Fatal(err)
	}
	var state string
	var recreate bool
	if err := conn.QueryRow(ctx, "SELECT state::text, recreate FROM public.upgrade WHERE id=$1", id).Scan(&state, &recreate); err != nil {
		t.Fatal(err)
	}
	if state != "completed" || recreate {
		t.Errorf("installed row state=%s recreate=%v, want completed with recreate cleared", state, recreate)
	}
	var actor *string
	if err := conn.QueryRow(ctx, `SELECT actor FROM public.upgrade_state_log
		WHERE upgrade_id=$1 AND old_state='scheduled' AND new_state='completed' ORDER BY id DESC LIMIT 1`, id).Scan(&actor); err != nil {
		t.Fatalf("state log has no scheduled -> completed transition: %v", err)
	}
	if actor == nil || *actor != "./sb install (repair)" {
		t.Errorf("scheduled -> completed actor=%v, want %q", actor, "./sb install (repair)")
	}
	var ran int
	if err := conn.QueryRow(ctx, `SELECT count(*) FROM public.upgrade_state_log WHERE upgrade_id=$1 AND new_state='in_progress'`, id).Scan(&ran); err != nil {
		t.Fatal(err)
	}
	if ran != 0 {
		t.Errorf("the scheduled recreate reached in_progress %d time(s); the install must not run it", ran)
	}
}
