package upgrade

import (
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// inPlaceCopyRuntime copies the database the way a runtime without Docker
// does (the Git runtime: rsync of a mounted data directory); every other
// Runtime method is unused here.
type inPlaceCopyRuntime struct {
	Runtime
	pgdata, snapshots string
}

func (r inPlaceCopyRuntime) DataPaths() (string, string) { return r.pgdata, r.snapshots }
func (r inPlaceCopyRuntime) SnapshotData(out io.Writer, dest, _ string) (string, error) {
	b, err := exec.Command("rsync", "-a", "--delete", "--stats", r.pgdata+"/", dest+"/").CombinedOutput()
	_, _ = out.Write(b)
	return string(b), err
}
func (r inPlaceCopyRuntime) RestoreData(out io.Writer, source string) error {
	b, err := exec.Command("rsync", "-a", "--delete", "--exclude=/"+OperatorConfigSnapshotDir+"/", source+"/", r.pgdata+"/").CombinedOutput()
	_, _ = out.Write(b)
	return err
}

// Observe reports every service stopped, as the rollback leaves them before
// the restore (restoreDatabase checks the volume is idle through it).
func (r inPlaceCopyRuntime) Observe(_ context.Context, _ ObserveQuery) ([]ServiceState, error) {
	var states []ServiceState
	for _, s := range []string{"db", "app", "worker", "rest"} {
		states = append(states, ServiceState{Service: s, State: "exited"})
	}
	return states, nil
}

// The upgrade backup and the rollback restore copy the database through the
// Runtime only: with a runtime that has no Docker, a backup and a restore
// round-trip the data and never run docker (a docker on PATH records any
// call and fails).
func TestBackupAndRestoreRunNoDockerOutsideTheRuntime(t *testing.T) {
	rsync, err := exec.LookPath("rsync")
	if err != nil {
		t.Skip("rsync not installed")
	}
	bin := t.TempDir()
	called := filepath.Join(t.TempDir(), "docker-called")
	if err := os.WriteFile(filepath.Join(bin, "docker"), []byte("#!/bin/sh\necho \"$@\" >> "+called+"\nexit 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(rsync, filepath.Join(bin, "rsync")); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)

	pgdata, snapshots, project := t.TempDir(), t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(pgdata, "PG_VERSION"), []byte("18\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	d := &Service{projDir: project, rt: inPlaceCopyRuntime{pgdata: pgdata, snapshots: snapshots}}
	progress := &ProgressLog{projDir: project}
	backup, err := d.backupDatabase(progress, "no-docker")
	if err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(backup.Path, "PG_VERSION")); string(got) != "18\n" {
		t.Fatalf("backup holds PG_VERSION %q, want the data", got)
	}
	if err := os.WriteFile(filepath.Join(pgdata, "PG_VERSION"), []byte("changed\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := d.restoreDatabase(progress, backup.Path); err != nil {
		t.Fatal(err)
	}
	if got, _ := os.ReadFile(filepath.Join(pgdata, "PG_VERSION")); string(got) != "18\n" {
		t.Fatalf("restored PG_VERSION %q, want the backup's", got)
	}
	if b, err := os.ReadFile(called); err == nil {
		t.Fatalf("docker ran: %s", b)
	}
}
