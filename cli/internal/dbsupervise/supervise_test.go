package dbsupervise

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

// fakePostgres stands in for start-postgres.sh: it writes its PID, runs
// until SIGINT, and leaves a marker on clean shutdown, like postgres's fast
// shutdown checkpoint.
const fakePostgres = `#!/bin/sh
echo $$ > "$DATA/pid"
trap 'echo clean > "$DATA/shutdown"; exit 0' INT
while :; do sleep 0.05; done
`

type rig struct {
	t            *testing.T
	data, backup string
	vol          Volumes
}

func newRig(t *testing.T) *rig {
	dir := t.TempDir()
	r := &rig{t: t, data: filepath.Join(dir, "data"), backup: filepath.Join(dir, "backup")}
	for _, d := range []string{r.data, r.backup} {
		if err := os.MkdirAll(d, 0700); err != nil {
			t.Fatal(err)
		}
	}
	r.vol = Volumes{DataDir: r.data, BackupDir: r.backup}
	t.Setenv("DATA", r.data)
	return r
}

func (r *rig) write(name, content string) {
	r.t.Helper()
	if err := os.WriteFile(filepath.Join(r.data, name), []byte(content), 0600); err != nil {
		r.t.Fatal(err)
	}
}

func (r *rig) read(name string) string {
	b, _ := os.ReadFile(filepath.Join(r.data, name))
	return string(b)
}

// pid waits for the next start of the fake postgres and consumes its PID.
func (r *rig) pid() int {
	r.t.Helper()
	for i := 0; i < 100; i++ {
		b, err := os.ReadFile(filepath.Join(r.data, "pid"))
		if n, cerr := strconv.Atoi(strings.TrimSpace(string(b))); err == nil && cerr == nil {
			_ = os.Remove(filepath.Join(r.data, "pid"))
			return n
		}
		time.Sleep(50 * time.Millisecond)
	}
	r.t.Fatal("postgres did not start")
	return 0
}

func (r *rig) start(ctx context.Context) chan int {
	script := filepath.Join(filepath.Dir(r.data), "postgres.sh")
	if err := os.WriteFile(script, []byte(fakePostgres), 0755); err != nil {
		r.t.Fatal(err)
	}
	s, err := New(Config{Command: []string{script}, BackupDir: r.backup, StopWait: 5 * time.Second, Poll: 50 * time.Millisecond})
	if err != nil {
		r.t.Fatal(err)
	}
	done := make(chan int, 1)
	go func() { done <- s.Run(ctx) }()
	return done
}

// The upgrade's sequence on either runtime: hold, snapshot, release; the
// failed migration changes data; hold, restore, release. The container
// stays up throughout and PostgreSQL gets a fast shutdown each time.
func TestHoldSnapshotRestoreKeepTheContainerRunning(t *testing.T) {
	if _, err := exec.LookPath("rsync"); err != nil {
		t.Skip("rsync not installed")
	}
	r := newRig(t)
	r.write("PG_VERSION", "18\n")
	r.write("table", "before upgrade\n")
	ctx, cancel := context.WithCancel(context.Background())
	done := r.start(ctx)
	first := r.pid()

	if err := r.vol.Restore(); err == nil {
		t.Fatal("restore without a snapshot must refuse")
	}
	if err := r.vol.Hold("snapshot before upgrade", 5*time.Second); err != nil {
		t.Fatal(err)
	}
	if r.read("shutdown") != "clean\n" {
		t.Fatal("postgres was not given a fast shutdown before the hold was reported")
	}
	if path, err := r.vol.Snapshot(); err != nil || path != filepath.Join(r.backup, Active) {
		t.Fatalf("snapshot: %q %v", path, err)
	}
	if err := r.vol.Release(); err != nil {
		t.Fatal(err)
	}
	second := r.pid()
	if second == first {
		t.Fatal("postgres was not started again after the release")
	}
	if _, err := os.Stat(filepath.Join(r.backup, HeldFile)); !os.IsNotExist(err) {
		t.Fatal("held marker left after postgres started again")
	}

	r.write("table", "half-migrated\n")
	r.write("new-file", "from failed migration\n")
	if err := r.vol.Hold("rollback", 5*time.Second); err != nil {
		t.Fatal(err)
	}
	if err := r.vol.Restore(); err != nil {
		t.Fatal(err)
	}
	if r.read("table") != "before upgrade\n" {
		t.Fatalf("restored content %q", r.read("table"))
	}
	if _, err := os.Stat(filepath.Join(r.data, "new-file")); !os.IsNotExist(err) {
		t.Fatal("restore kept a file the snapshot does not have")
	}
	if r.vol.RestoreInterrupted() {
		t.Fatal("restore marker left after a finished restore")
	}
	if err := r.vol.Release(); err != nil {
		t.Fatal(err)
	}
	if r.pid() == second {
		t.Fatal("postgres was not started again after the restore")
	}

	cancel()
	select {
	case code := <-done:
		if code != 0 {
			t.Fatalf("exit %d", code)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("supervisor did not stop")
	}
}

// A db container that starts while a hold is set (pod rescheduled or
// restarted mid-restore) keeps PostgreSQL stopped and says so; PostgreSQL
// starts only when the upgrader releases.
func TestHoldSetAtStartKeepsPostgresStopped(t *testing.T) {
	r := newRig(t)
	if err := os.WriteFile(filepath.Join(r.backup, HoldFile), []byte("restore in progress\n"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := r.start(ctx)
	if err := r.vol.Hold("upgrader re-run", 5*time.Second); err != nil {
		t.Fatal(err)
	}
	time.Sleep(300 * time.Millisecond)
	if _, err := os.Stat(filepath.Join(r.data, "pid")); err == nil {
		t.Fatal("postgres started while the hold was set")
	}
	if err := r.vol.Release(); err != nil {
		t.Fatal(err)
	}
	r.pid()
	cancel()
	<-done
}

func TestContainerExitsWithPostgresExitCode(t *testing.T) {
	dir := t.TempDir()
	s, err := New(Config{Command: []string{"sh", "-c", "exit 3"}, BackupDir: dir})
	if err != nil {
		t.Fatal(err)
	}
	if code := s.Run(context.Background()); code != 3 {
		t.Fatalf("exit code %d, want postgres's own 3", code)
	}
}
