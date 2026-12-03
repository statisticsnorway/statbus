package upgrade

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// TestRollbackTailStoppedLeavesMarkerForSuccessor drives the real
// restoreAndFinalize with the service context already cancelled, which is what
// a SIGTERM to the upgrade service does (Service.Run's signal.NotifyContext)
// while a rollback is under way: systemctl stop on a server, a pod deletion on
// Kubernetes (hug rh79ga). The stop says nothing about the database, so the
// rollback must not record a failure. It returns an error that carries
// context.Canceled and leaves the held marker as it was (Step rollback, no
// failure code), so the next start continues the rollback through
// routeHeldRecoveryFlag instead of holding the site closed.
//
// No database is needed: the stopped tail returns before any row write.
func TestRollbackTailStoppedLeavesMarkerForSuccessor(t *testing.T) {
	projDir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(projDir, "tmp"), 0755); err != nil {
		t.Fatal(err)
	}
	// Any docker call that still runs answers "nothing is running", so a
	// containment check, if reached, observes the clients stopped.
	shimDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(shimDir, "docker"), []byte("#!/bin/sh\ncase \"$*\" in *\"compose ps\"*) echo '[]';; esac\nexit 0\n"), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", shimDir+string(os.PathListSeparator)+os.Getenv("PATH"))

	d := NewService(projDir, false, "test", "")
	const id = 26
	if err := d.writeUpgradeFlag(id, "afed350dd10a7dc4d98747641822cb7eaeec0ef1", nil, "scheduled", "scheduled", false); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(d.releaseUpgradeFlagLockKeepingFile)
	if err := d.recordRollbackCommit(); err != nil {
		t.Fatal(err)
	}
	before, err := ReadFlagFile(projDir)
	if err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancel() // the stop arrived

	progress := NewUpgradeLog(projDir, id, "afed350d", time.Now().UTC())
	defer progress.Close()
	done := make(chan struct{})
	var restoreErr error
	go func() {
		defer close(done)
		_, restoreErr = d.restoreAndFinalize(ctx, id, "afed350d", nil, "migration failed", "", 0, progress)
	}()
	select {
	case <-done:
	case <-time.After(20 * time.Second):
		t.Fatal("restoreAndFinalize did not return within 20s of a stop")
	}

	if !errors.Is(restoreErr, context.Canceled) {
		t.Fatalf("restoreAndFinalize returned %v, want an error carrying context.Canceled", restoreErr)
	}
	after, err := ReadFlagFile(projDir)
	if err != nil {
		t.Fatalf("the marker must stay for the successor: %v", err)
	}
	if after.Phase != before.Phase || after.Step != StepRollback || after.RollbackFailureCode != "" || after.RollbackFailure != "" {
		t.Fatalf("marker after a stop: phase %q step %q failure %q (%s); want phase %q step %q and no failure recorded",
			after.Phase, after.Step, after.RollbackFailureCode, after.RollbackFailure, before.Phase, StepRollback)
	}
	if routeHeldRecoveryFlag(*after) != recoveryRouteRollback {
		t.Fatalf("the successor's route for the marker is %v, want recoveryRouteRollback (continue the rollback)", routeHeldRecoveryFlag(*after))
	}
}

// TestRollbackStoppedClassification pins what counts as a stop: the service
// context cancelled (whatever the failing step reported, e.g. a child killed
// by the same SIGTERM), or an error that carries context.Canceled. A context
// deadline is a real timeout and stays a failure.
func TestRollbackStoppedClassification(t *testing.T) {
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	expired, cancelExpired := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
	defer cancelExpired()
	killed := errors.New("rsync: signal: terminated")
	for _, tc := range []struct {
		name string
		ctx  context.Context
		err  error
		want bool
	}{
		{"stopped service, child killed by the signal", cancelled, killed, true},
		{"error carrying Canceled", context.Background(), fmt.Errorf("switch db on: %w", context.Canceled), true},
		{"running service, real failure", context.Background(), killed, false},
		{"timeout is a failure", expired, fmt.Errorf("wait: %w", context.DeadlineExceeded), false},
		{"no error", cancelled, nil, false},
	} {
		if got := rollbackStopped(tc.ctx, tc.err); got != tc.want {
			t.Errorf("%s: rollbackStopped = %t, want %t", tc.name, got, tc.want)
		}
	}
}
