package upgrade

import "testing"

// A completed rollback ends the process with exit 75. ./sb install registers
// the upgrader restart as before-exit work, because the exit skips its defers
// (pzrav8): the work runs first, then the process exits with 75.
func TestExitRolledBackRunsBeforeExitWorkThenExits75(t *testing.T) {
	var events []string
	saved := exitProcess
	exitProcess = func(code int) {
		if code == 75 {
			events = append(events, "exit 75")
			return
		}
		events = append(events, "exit other")
	}
	t.Cleanup(func() { exitProcess = saved })

	d := &Service{}
	d.SetBeforeRolledBackExit(func() { events = append(events, "start upgrader") })
	d.exitRolledBack()

	if len(events) != 2 || events[0] != "start upgrader" || events[1] != "exit 75" {
		t.Fatalf("events = %q, want [\"start upgrader\" \"exit 75\"]", events)
	}
}

// The daemon registers nothing: systemd restarts it after exit 75.
func TestExitRolledBackWithoutBeforeExitWorkExits75(t *testing.T) {
	var codes []int
	saved := exitProcess
	exitProcess = func(code int) { codes = append(codes, code) }
	t.Cleanup(func() { exitProcess = saved })

	(&Service{}).exitRolledBack()

	if len(codes) != 1 || codes[0] != 75 {
		t.Fatalf("exit codes = %v, want [75]", codes)
	}
}
