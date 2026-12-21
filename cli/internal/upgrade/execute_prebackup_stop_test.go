package upgrade

import (
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
)

// TestExecuteUpgradePreBackupStopsClientsThenDatabase drives a claimed upgrade
// through executeUpgrade over the docker log shim to the pre-backup stops: the
// clients stop first (step 3), then the database (step 4). The database stop
// fails, so the flow takes its pre-backup abort and nothing past the stops runs.
func TestExecuteUpgradePreBackupStopsClientsThenDatabase(t *testing.T) {
	git := newGitRepoFixture(t)
	t.Setenv("HOME", t.TempDir())
	logPath := installParkedSuccessorConvergenceShim(t, git.newSHA[:8], git.oldSHA[:8], false)
	inner, err := exec.LookPath("docker")
	if err != nil {
		t.Fatal(err)
	}
	wrapDir := t.TempDir()
	wrapper := `#!/bin/sh
case "$*" in
  *" pull"*) printf '%s\n' "$*" >> "$STATBUS_TEST_DOCKER_LOG"; exit 0 ;;
  "compose stop db") printf '%s\n' "$*" >> "$STATBUS_TEST_DOCKER_LOG"; echo "synthetic database stop failure" >&2; exit 43 ;;
esac
exec ` + inner + ` "$@"
`
	if err := os.WriteFile(filepath.Join(wrapDir, "docker"), []byte(wrapper), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", wrapDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	astraSignatureBoundary(t)
	unavailable := false
	astraManifestBoundary(t, &unavailable)

	pg := newParkRecorderPG(t)
	host, port, _ := net.SplitHostPort(pg.addr)
	env := "CADDY_DB_BIND_ADDRESS=" + host + "\nCADDY_DB_PORT=" + port + "\nPOSTGRES_APP_DB=review\nPOSTGRES_ADMIN_USER=review\nPOSTGRES_ADMIN_PASSWORD=\n"
	if err := os.WriteFile(filepath.Join(git.dir, ".env"), []byte(env), 0o644); err != nil {
		t.Fatal(err)
	}

	db := &astraClaimDB{state: "scheduled", target: git.newSHA, from: git.oldSHA}
	d := &Service{projDir: git.dir, version: git.oldSHA, queryConn: astraClaimConnection(t, db), allowedSignersPath: "review-boundary"}
	d.captureSourceServingImageIdentitiesForTest = func(context.Context) error { return nil }
	t.Cleanup(func() { _ = d.removeUpgradeFlag(); _ = d.setMaintenance(false, "") })
	claim, err := d.claimScheduledUpgrade(context.Background(), 33)
	if err != nil {
		t.Fatal(err)
	}
	// Past the claim, the flow's own best-effort SQL (ping, read-only guard,
	// worker read) meets the permissive recorder; the claim fixture admits
	// only the claim protocol.
	cfg, err := pgx.ParseConfig("postgres://review@" + pg.addr + "/review?sslmode=disable")
	if err != nil {
		t.Fatal(err)
	}
	cfg.DefaultQueryExecMode = pgx.QueryExecModeSimpleProtocol
	if d.queryConn, err = pgx.ConnectConfig(context.Background(), cfg); err != nil {
		t.Fatal(err)
	}
	err = d.executeUpgrade(context.Background(), claim.Snapshot, "v2026.09.99", claim.CommitTags, "scheduled", "scheduled", false)
	t.Logf("executeUpgrade error: %v", err)
	if err == nil || !strings.Contains(err.Error(), "could not stop database for consistent backup") {
		t.Fatalf("want the database-stop abort, got %v", err)
	}
	log := readParkedTargetDockerLog(t, logPath)
	clients := strings.Index(log, "compose stop app worker rest\n")
	database := strings.Index(log, "compose stop db\n")
	if clients < 0 || database < clients {
		t.Fatalf("pre-backup stops must be clients then database:\n%s", log)
	}
}
