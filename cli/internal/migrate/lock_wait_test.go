package migrate

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeCloser struct{}

func (fakeCloser) Close() error { return nil }

// stubUp replaces Up's count, lock and apply for one test and records whether the lock was taken.
func stubUp(t *testing.T, pending int) *bool {
	t.Helper()
	locked := false
	oldCount, oldLock, oldRun := countPendFn, acquireLockFn, runUpFn
	countPendFn = func(string, int64, bool) (int, error) { return pending, nil }
	acquireLockFn = func(context.Context, string) (io.Closer, error) {
		locked = true
		return fakeCloser{}, nil
	}
	runUpFn = func(string, int64, bool, bool) (int, error) { return 0, nil }
	t.Cleanup(func() { countPendFn, acquireLockFn, runUpFn = oldCount, oldLock, oldRun })
	return &locked
}

// The upgrader's boot migrate on a running box has nothing to apply; it must not wait for the
// worker's running task, so it takes no migrate lock.
func TestUpWithNothingPendingTakesNoLock(t *testing.T) {
	locked := stubUp(t, 0)
	if err := Up(t.TempDir(), 0, true, false); err != nil {
		t.Fatal(err)
	}
	if *locked {
		t.Fatal("Up with 0 pending migrations took the migrate_up lock")
	}
}

func TestUpWithPendingMigrationsTakesTheLock(t *testing.T) {
	locked := stubUp(t, 2)
	if err := Up(t.TempDir(), 0, true, false); err != nil {
		t.Fatal(err)
	}
	if !*locked {
		t.Fatal("Up with pending migrations did not take the migrate_up lock")
	}
}

func TestLockWaitMessageNamesTheRunningTask(t *testing.T) {
	got := lockWaitMessage("task|derive_units_phase (task 812)|95\n", 61*time.Second)
	want := "Waiting 1m1s for the migrate lock, held by: worker task derive_units_phase (task 812), running 95s. Ctrl-C applies nothing; ./sb migrate up --now stops the worker instead of waiting."
	if got != want {
		t.Fatalf("lockWaitMessage =\n%s\nwant\n%s", got, want)
	}
	got = lockWaitMessage("migrate|statbus-migrate-4242|12\n", 30*time.Second)
	want = "Waiting 30s for the migrate lock, held by: another migrate up (statbus-migrate-4242), started 12s ago. Ctrl-C applies nothing; ./sb migrate up --now stops the worker instead of waiting."
	if got != want {
		t.Fatalf("lockWaitMessage =\n%s\nwant\n%s", got, want)
	}
}

type lockedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *lockedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *lockedBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// While it waits, migrate up repeats the message each interval and stops when the lock is granted.
func TestReportLockWaitRepeatsUntilStopped(t *testing.T) {
	old := lockHoldersFn
	calls := 0
	lockHoldersFn = func(string) (string, error) {
		calls++
		if calls == 2 {
			return "", errors.New("connection refused")
		}
		return "task|collect_changes (task 7)|3", nil
	}
	t.Cleanup(func() { lockHoldersFn = old })

	var out lockedBuffer
	stop := reportLockWait(t.TempDir(), &out, 20*time.Millisecond)
	time.Sleep(110 * time.Millisecond)
	stop()
	printed := out.String()
	time.Sleep(50 * time.Millisecond)
	if out.String() != printed {
		t.Fatal("reportLockWait printed after stop")
	}
	if n := strings.Count(printed, "held by: worker task collect_changes (task 7), running 3s."); n < 3 {
		t.Fatalf("want at least 3 reports naming the task, got %d:\n%s", n, printed)
	}
	if !strings.Contains(printed, "could not read its holders: connection refused") {
		t.Fatalf("a failed read is not reported:\n%s", printed)
	}
}
