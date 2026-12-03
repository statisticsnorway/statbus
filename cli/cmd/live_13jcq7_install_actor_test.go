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

// 13jcq7: dev is upgraded by ./sb install, which completes the discovered
// ('available') row of the version it installed. The state log must name
// ./sb install as the actor of that available -> completed change; it recorded
// no actor, so /admin/upgrades showed no one as upgrader.
func Test13jcq7InstallCompletesAvailableRowAsItsActor(t *testing.T) {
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
	git("commit", "--allow-empty", "-qm", "13jcq7 installed candidate")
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
	// Dev's deploy: the version is discovered (available), never scheduled, and
	// ./sb install installs it.
	detectInstallState = func(string, string) (install.State, *install.Detail, error) {
		return install.StateNothingScheduled, &install.Detail{}, nil
	}
	runInstallStepTableTestHook = func() error { return nil }
	var id int
	if err := conn.QueryRow(ctx, `INSERT INTO public.upgrade(commit_sha,committed_at,commit_tags,commit_version,summary,release_status,state,scheduled_at,recreate)
		VALUES($1,now(),'{v2026.12.2-rc.02}','v2026.12.2-rc.02','13jcq7 discovered','prerelease','available',NULL,false) RETURNING id`, sha).Scan(&id); err != nil {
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
	var actor, actorSource *string
	if err := conn.QueryRow(ctx, `SELECT actor, actor_source::text FROM public.upgrade_state_log
		WHERE upgrade_id=$1 AND old_state='available' AND new_state='completed' ORDER BY id DESC LIMIT 1`, id).Scan(&actor, &actorSource); err != nil {
		t.Fatalf("state log has no available -> completed transition: %v", err)
	}
	if actor == nil || *actor != "./sb install" || actorSource == nil || *actorSource != "self-reported" {
		t.Errorf("available -> completed actor=%v source=%v, want %q self-reported", actor, actorSource, "./sb install")
	}
}
