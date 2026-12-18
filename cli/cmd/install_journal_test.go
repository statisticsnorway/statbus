package cmd

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// A failed lifecycle action carries the unit's journal tail, read through
// the host's UpgraderManager (journalctl --user on a server).
func TestServiceFailureWithJournal(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "journalctl")
	if err := os.WriteFile(script, []byte("#!/bin/sh\nprintf '%s\\n' \"$*\"\nprintf '%s\\n' 'service root cause'\n"), 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	onPlatform(t, platform.Server, false)
	cause := errors.New("start timed out")
	err := serviceFailureWithJournal("enable service", "statbus-upgrader@statbus.service", cause)
	if !errors.Is(err, cause) || !strings.Contains(err.Error(), "--user -u statbus-upgrader@statbus.service -n 40 --no-pager") || !strings.Contains(err.Error(), "service root cause") {
		t.Fatalf("missing journal or cause: %v", err)
	}
}

// Review round 2: the final drifted-unit restart dispatch must also surface
// the journal, not only enable/reset-failed. STATBUS-527: the dispatch goes
// through submitUpgraderAction (upgrader.go), the one start/stop
// implementation, which routes failures through serviceFailureWithJournal.
func TestReconcileRestartUsesJournalHelper_STATBUS422(t *testing.T) {
	src, err := os.ReadFile("install.go")
	if err != nil {
		t.Fatal(err)
	}
	start := strings.Index(string(src), "var dispatchUpgradeDaemonFinalAction")
	if start < 0 {
		t.Fatal("reconcile-restart branch not found")
	}
	window := string(src)[start : start+900]
	if !strings.Contains(window, `submitUpgraderAction(instance, string(action), true)`) {
		t.Fatal("nonblocking final lifecycle dispatch missing (must be --no-block while the install flock is held)")
	}
	shared, err := os.ReadFile("upgrader.go")
	if err != nil {
		t.Fatal(err)
	}
	action := funcBody(t, string(shared), "func submitUpgraderAction(")
	if !strings.Contains(action, "serviceFailureWithJournal(") {
		t.Fatal("final lifecycle failure must go through serviceFailureWithJournal")
	}
}
