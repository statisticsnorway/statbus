package cmd

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The hold before Seed waits until its release file exists, then returns.
func TestHoldBeforeSeedForTestWaitsForRelease(t *testing.T) {
	release := filepath.Join(t.TempDir(), "release")
	t.Setenv("STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED", release)
	done := make(chan error, 1)
	go func() { done <- holdBeforeSeedForTest() }()
	select {
	case err := <-done:
		t.Fatalf("hold returned before release: %v", err)
	case <-time.After(500 * time.Millisecond):
	}
	if err := os.WriteFile(release, nil, 0o644); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("hold returned %v after release", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("hold did not return within 5s of release")
	}
}

// Without the variable the installer proceeds at once.
func TestHoldBeforeSeedForTestUnsetProceeds(t *testing.T) {
	t.Setenv("STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED", "")
	if err := holdBeforeSeedForTest(); err != nil {
		t.Fatal(err)
	}
}

// A value that is not an absolute path is refused, never waited on.
func TestHoldBeforeSeedForTestRefusesRelativePath(t *testing.T) {
	t.Setenv("STATBUS_INSTALL_TEST_HOLD_BEFORE_SEED", "1")
	if err := holdBeforeSeedForTest(); err == nil {
		t.Fatal("relative value was accepted")
	}
}
