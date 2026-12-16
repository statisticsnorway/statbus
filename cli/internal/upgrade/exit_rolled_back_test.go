package upgrade

import "testing"

// rollback() ends the process once its outcome is written. ./sb install
// registers the upgrader restart as before-exit work, because the exit skips its
// defers (pzrav8): the work runs first, then the process exits.
func observeExitAfterRollback(t *testing.T, d *Service, degraded bool) []string {
	t.Helper()
	var events []string
	saved := exitProcess
	exitProcess = func(code int) {
		switch code {
		case 75:
			events = append(events, "exit 75")
		case 1:
			events = append(events, "exit 1")
		default:
			events = append(events, "exit other")
		}
	}
	t.Cleanup(func() { exitProcess = saved })
	d.exitAfterRollback(degraded)
	return events
}

func assertEvents(t *testing.T, got []string, want ...string) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("events = %q, want %q", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("events = %q, want %q", got, want)
		}
	}
}

// A one-shot caller (./sb install) whose rollback brought the previous version
// back: the upgrader starts, then exit 75, which install.sh reports as a clean
// rollback.
func TestExitAfterRollbackOneShotRolledBackStartsUpgraderThenExits75(t *testing.T) {
	var events []string
	d := &Service{}
	d.SetBeforeRolledBackExit(func() { events = append(events, "start upgrader") })
	events = append(events, observeExitAfterRollback(t, d, false)...)
	assertEvents(t, events, "start upgrader", "exit 75")
}

// A one-shot caller whose rollback is held or incomplete: the site stays closed,
// so the process exits 1, never the clean-rollback 75. The upgrader still
// starts; it idles on the hold.
func TestExitAfterRollbackOneShotDegradedStartsUpgraderThenExits1(t *testing.T) {
	var events []string
	d := &Service{}
	d.SetBeforeRolledBackExit(func() { events = append(events, "start upgrader") })
	events = append(events, observeExitAfterRollback(t, d, true)...)
	assertEvents(t, events, "start upgrader", "exit 1")
}

// The daemon registers nothing and exits 75 on every outcome: systemd restarts
// it, and the next boot idles on a hold or finishes pending cleanup.
func TestExitAfterRollbackDaemonExits75OnEveryOutcome(t *testing.T) {
	for _, degraded := range []bool{false, true} {
		d := &Service{runningAsService: true}
		assertEvents(t, observeExitAfterRollback(t, d, degraded), "exit 75")
	}
}
