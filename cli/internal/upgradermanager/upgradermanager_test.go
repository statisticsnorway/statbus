package upgradermanager

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

// supervised runs a supervisor manager on a simple unit (sleep) with its
// control socket, as the pod runs one, and returns the UpgraderManager for
// it.
func supervised(t *testing.T) (Supervisor, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "um")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	unitDir := filepath.Join(dir, "units")
	if err := os.MkdirAll(unitDir, 0o755); err != nil {
		t.Fatal(err)
	}
	unit := "[Unit]\nDescription=test\n[Service]\nType=simple\nExecStart=/bin/sleep 600\nRestart=always\nRestartSec=1\nTimeoutStopSec=2\n"
	if err := os.WriteFile(filepath.Join(unitDir, "statbus-upgrader@.service"), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
	j, err := supervisor.OpenJournal(filepath.Join(dir, "journal"), 0, nil)
	if err != nil {
		t.Fatal(err)
	}
	m := supervisor.NewManager(unitDir, supervisor.Specifiers{Home: dir, User: "statbus"}, j, filepath.Join(dir, "notify"), os.Environ())
	stop := make(chan struct{})
	go supervisor.Reap(stop, m.Reap)
	sock := filepath.Join(dir, "control")
	l, err := supervisor.ServeControl(sock, m)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		m.StopAll()
		close(stop)
		_ = l.Close()
		_ = j.Close()
	})
	return Supervisor{Socket: sock}, unitDir
}

// What sb install does with the upgrader in the pod, through the manager:
// enable, start, read its state, take it down for a repair (hold, kill,
// stop, reset-failed, release) and start it again.
func TestSupervisorManagesTheUnit(t *testing.T) {
	m, unitDir := supervised(t)
	const unit = "statbus-upgrader@statbus.service"
	if got, err := m.EnabledState(unit); err != nil || got != "disabled" {
		t.Fatalf("EnabledState before enable: %q %v", got, err)
	}
	for _, step := range []func() error{
		m.Reload,
		func() error { return m.Enable(unit) },
		func() error { return m.Start(unit, false) },
	} {
		if err := step(); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Join(unitDir, "enabled", unit)); err != nil {
		t.Fatal(err)
	}
	if got, _ := m.ActiveState(unit); got != "active" {
		t.Fatalf("ActiveState: %q", got)
	}
	pid, err := m.Property(unit, "MainPID")
	if n, _ := strconv.Atoi(pid); err != nil || n == 0 {
		t.Fatalf("MainPID: %q %v", pid, err)
	}
	for _, step := range []func() error{
		func() error { return m.Hold(unit) },
		func() error { return m.Kill(unit) },
	} {
		if err := step(); err != nil {
			t.Fatal(err)
		}
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		if st, _ := m.ActiveState(unit); st == "failed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the killed held unit did not end failed")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if got, _ := m.EnabledState(unit); got != "held" {
		t.Fatalf("EnabledState while held: %q", got)
	}
	if err := m.Start(unit, false); err == nil || !strings.Contains(err.Error(), "held") {
		t.Fatalf("Start while held: %v", err)
	}
	for _, step := range []func() error{
		func() error { return m.Stop(unit, false) },
		func() error { return m.ResetFailed(unit) },
		func() error { return m.Release(unit) },
	} {
		if err := step(); err != nil {
			t.Fatal(err)
		}
	}
	if got, _ := m.Property(unit, "NRestarts"); got != "0" {
		t.Fatalf("NRestarts after reset-failed: %q", got)
	}
	if err := m.Restart(unit, false); err != nil {
		t.Fatal(err)
	}
	if got, _ := m.ActiveState(unit); got != "active" {
		t.Fatalf("after restart: %q", got)
	}
	if out, err := m.Journal(unit, 20); err != nil || !strings.Contains(out, "statbus-upgrader[") || !strings.Contains(out, "Not restarting: the unit is held.") {
		t.Fatalf("Journal: %q %v", out, err)
	}
	if err := m.KeepAfterLogout("statbus"); err != nil {
		t.Fatal(err)
	}
}

// The legacy unit name has no file in a pod: not-found, inactive, and no
// enabled state, as systemd answers on a server that never had it.
func TestSupervisorUnknownUnit(t *testing.T) {
	m, _ := supervised(t)
	const legacy = "statbus-upgrade@statbus.service"
	if got, err := m.Property(legacy, "LoadState"); err != nil || got != "not-found" {
		t.Fatalf("LoadState: %q %v", got, err)
	}
	if got, err := m.ActiveState(legacy); err != nil || got != "inactive" {
		t.Fatalf("ActiveState: %q %v", got, err)
	}
	if _, err := m.EnabledState(legacy); !errors.Is(err, supervisor.ErrNotFound) {
		t.Fatalf("EnabledState: %v", err)
	}
	if err := m.Start(legacy, false); !errors.Is(err, supervisor.ErrNotFound) {
		t.Fatalf("Start: %v", err)
	}
}

// Without a supervisor listening the manager says where it looked.
func TestSupervisorAbsent(t *testing.T) {
	m := Supervisor{Socket: filepath.Join(t.TempDir(), "control")}
	if _, err := m.ActiveState("statbus-upgrader@statbus.service"); err == nil || !strings.Contains(err.Error(), "statbus-upgrader supervisor") {
		t.Fatalf("%v", err)
	}
}

// Systemd issues the systemctl commands a server's sb has always issued.
func TestSystemdCommands(t *testing.T) {
	var calls []string
	m := Systemd{Run: func(args ...string) (string, error) {
		calls = append(calls, strings.Join(args, " "))
		switch args[0] {
		case "is-active":
			return "inactive\n", errors.New("exit status 3")
		case "is-enabled":
			return "enabled\n", nil
		case "show":
			return "7\n", nil
		}
		return "", nil
	}}
	const u = "statbus-upgrader@statbus.service"
	_ = m.Reload()
	_ = m.Enable(u)
	_ = m.Start(u, true)
	_ = m.Restart(u, false)
	_ = m.Hold(u)
	_ = m.Kill(u)
	_ = m.Stop(u, false)
	_ = m.Stop(u, true)
	_ = m.ResetFailed(u)
	_ = m.Release(u)
	_ = m.Disable(u)
	if st, err := m.ActiveState(u); st != "inactive" || err != nil {
		t.Fatalf("ActiveState: %q %v", st, err)
	}
	if st, err := m.EnabledState(u); st != "enabled" || err != nil {
		t.Fatalf("EnabledState: %q %v", st, err)
	}
	if v, err := m.Property(u, "NRestarts"); v != "7" || err != nil {
		t.Fatalf("Property: %q %v", v, err)
	}
	want := []string{
		"daemon-reload", "enable " + u, "--no-block start " + u, "restart " + u,
		"mask --runtime " + u, "kill --signal=SIGKILL " + u, "stop " + u, "--no-block stop " + u, "reset-failed " + u,
		"unmask --runtime " + u, "disable " + u, "is-active " + u, "is-enabled " + u,
		"show " + u + " -p NRestarts --value",
	}
	if strings.Join(calls, "\n") != strings.Join(want, "\n") {
		t.Fatalf("calls:\n%s\nwant:\n%s", strings.Join(calls, "\n"), strings.Join(want, "\n"))
	}
}
