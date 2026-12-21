//go:build livedb

package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestCleanStaleMaintenanceKeepsTheSiteClosedWhileAnUpgradeMarkerIsHeld runs the
// REAL boot-time cleanStaleMaintenance against the REAL local database. A held
// rollback (here ROLLBACK_FAILED_DB_RESTORE, phase rollback-restore-failed) keeps
// its marker and the maintenance file while its row already reads failed, so no
// row is in_progress. The daemon booting in that state (./sb install restarting
// the upgrader, a reboot) must leave the site closed until ./sb install settles
// the rollback (pzrav8 arc rollback-restore-failed-install, run 49847223626).
//
// go test -tags livedb -count=1 -run TestCleanStaleMaintenance ./internal/upgrade
func TestCleanStaleMaintenanceKeepsTheSiteClosedWhileAnUpgradeMarkerIsHeld(t *testing.T) {
	d := NewService(findProjDir(t), false, "test", "")
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if err := d.loadConfig(); err != nil {
		t.Fatalf("loadConfig: %v", err)
	}
	if err := d.connect(ctx); err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer d.Close()
	var inProgress int
	if err := d.queryConn.QueryRow(ctx, "SELECT count(*) FROM public.upgrade WHERE state = 'in_progress'").Scan(&inProgress); err != nil {
		t.Fatal(err)
	}
	if inProgress != 0 {
		t.Fatalf("precondition: %d upgrade rows are in_progress on the local database, want 0", inProgress)
	}

	// The marker and the maintenance file live in scratch directories.
	d.projDir = t.TempDir()
	home := t.TempDir()
	t.Setenv("HOME", home)
	maintenance := maintenanceFlagHostPath(d.projDir)
	if err := os.MkdirAll(filepath.Dir(maintenance), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(maintenance, []byte("upgrade 34\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := d.writeUpgradeFlag(34, strings.Repeat("b", 40), []string{"v1.0.0-rc.34"}, "test", "test", false); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = d.removeUpgradeFlag() })
	if err := d.mutateHeldFlag(func(flag *UpgradeFlag) {
		flag.Phase = PhaseRollbackRestoreFailed
		flag.RollbackFailureCode = "ROLLBACK_FAILED_DB_RESTORE"
	}); err != nil {
		t.Fatal(err)
	}

	d.cleanStaleMaintenance(ctx)
	if _, err := os.Stat(maintenance); err != nil {
		t.Fatalf("with a held rollback marker the maintenance file is gone (%v), want it kept: the site must stay closed", err)
	}

	// Once the marker is gone and no row is in_progress, the file is stale and goes.
	if err := d.removeUpgradeFlag(); err != nil {
		t.Fatal(err)
	}
	d.cleanStaleMaintenance(ctx)
	if _, err := os.Stat(maintenance); !os.IsNotExist(err) {
		t.Fatalf("without a marker the maintenance file is still there (stat: %v), want it removed as stale", err)
	}
}
