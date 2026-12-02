package dbsupervise

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// The upgrader's side of the hold: it runs where the db's data and backup
// volumes are mounted (the host on a server, the upgrader pod on
// Kubernetes), asks the supervisor to stop PostgreSQL, and then copies the
// data directory itself, the same file copy on both runtimes.

// Snapshot directory names, the same state-by-name scheme as the standalone
// upgrader (cli/internal/upgrade exec.go): a snapshot is complete iff it is
// named Active; Syncing is a partial copy and the incremental base of the
// next snapshot.
const (
	Active  = "pre-upgrade-active"
	Syncing = "pre-upgrade-syncing"
	// RestoringMarker means a restore began and has not finished: PGDATA may
	// be part old, part snapshot. The hold stays set until the restore ends,
	// so PostgreSQL never opens the mixed directory; the next upgrader run
	// sees RestoreInterrupted and restores again before it releases.
	RestoringMarker = "restore-in-progress"
)

// Volumes are the db's volumes as the upgrader mounts them.
type Volumes struct {
	DataDir   string // PGDATA as mounted by the upgrader
	BackupDir string // the backup volume, shared with the supervisor
}

// Hold asks the supervisor to stop PostgreSQL and waits until it reports
// PostgreSQL stopped. The hold outlives the upgrader and the db container;
// Release ends it.
func (v Volumes) Hold(reason string, limit time.Duration) error {
	if err := v.SetHold(reason); err != nil {
		return err
	}
	return v.WaitHeld(limit)
}

// SetHold asks for PostgreSQL to be stopped without waiting: a rollback
// sets it before the db pod is replaced, so the replacement starts held.
// A held marker from an earlier hold is removed first, so WaitHeld reports
// only a supervisor that saw this hold.
func (v Volumes) SetHold(reason string) error {
	if err := os.Remove(filepath.Join(v.BackupDir, HeldFile)); err != nil && !os.IsNotExist(err) {
		return err
	}
	if err := writeDurable(filepath.Join(v.BackupDir, HoldFile), reason+"\n"); err != nil {
		return fmt.Errorf("set hold: %w", err)
	}
	return nil
}

// WaitHeld waits until the supervisor reports PostgreSQL stopped.
func (v Volumes) WaitHeld(limit time.Duration) error {
	deadline := time.Now().Add(limit)
	for {
		if _, err := os.Stat(filepath.Join(v.BackupDir, HeldFile)); err == nil {
			return nil
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("db supervisor did not stop PostgreSQL within %s (no %s in %s)", limit, HeldFile, v.BackupDir)
		}
		time.Sleep(500 * time.Millisecond)
	}
}

// Held reports whether a hold is set.
func (v Volumes) Held() bool {
	_, err := os.Stat(filepath.Join(v.BackupDir, HoldFile))
	return err == nil
}

// Release removes the hold; the supervisor starts PostgreSQL again.
func (v Volumes) Release() error {
	if err := os.Remove(filepath.Join(v.BackupDir, HoldFile)); err != nil && !os.IsNotExist(err) {
		return err
	}
	return nil
}

// Snapshot copies the held data directory into Syncing, makes it durable
// and publishes it as Active. The caller holds PostgreSQL stopped.
func (v Volumes) Snapshot() (string, error) {
	active := filepath.Join(v.BackupDir, Active)
	syncing := filepath.Join(v.BackupDir, Syncing)
	if _, err := os.Stat(active); err == nil {
		if _, err := os.Stat(syncing); err == nil {
			return "", fmt.Errorf("both %s and %s exist; resolve by hand", Active, Syncing)
		}
		// Rename, never recopy: the old snapshot is the incremental base.
		if err := os.Rename(active, syncing); err != nil {
			return "", err
		}
	}
	if err := os.MkdirAll(syncing, 0700); err != nil {
		return "", err
	}
	if err := rsync(v.DataDir+"/", syncing+"/"); err != nil {
		return "", err
	}
	if err := syncFS(); err != nil {
		return "", err
	}
	if err := os.Rename(syncing, active); err != nil {
		return "", err
	}
	return active, nil
}

// HasSnapshot reports whether a complete snapshot exists.
func (v Volumes) HasSnapshot() bool {
	info, err := os.Stat(filepath.Join(v.BackupDir, Active, "PG_VERSION"))
	return err == nil && !info.IsDir()
}

// Restore makes the held data directory equal to the Active snapshot.
// Without a complete snapshot it refuses and leaves the data untouched.
func (v Volumes) Restore() error {
	if !v.HasSnapshot() {
		return errors.New("no complete snapshot at " + filepath.Join(v.BackupDir, Active))
	}
	marker := filepath.Join(v.BackupDir, RestoringMarker)
	if err := writeDurable(marker, filepath.Join(v.BackupDir, Active)+"\n"); err != nil {
		return err
	}
	if err := rsync(filepath.Join(v.BackupDir, Active)+"/", v.DataDir+"/"); err != nil {
		return err
	}
	if err := syncFS(); err != nil {
		return err
	}
	return os.Remove(marker)
}

// RestoreInterrupted reports a restore that began and did not finish.
func (v Volumes) RestoreInterrupted() bool {
	_, err := os.Stat(filepath.Join(v.BackupDir, RestoringMarker))
	return err == nil
}

func rsync(src, dst string) error {
	out, err := exec.Command("rsync", "-a", "--delete", src, dst).CombinedOutput()
	if err != nil {
		return fmt.Errorf("rsync %s %s: %v: %s", src, dst, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func syncFS() error {
	if out, err := exec.Command("sync").CombinedOutput(); err != nil {
		return fmt.Errorf("sync: %v: %s", err, out)
	}
	return nil
}
