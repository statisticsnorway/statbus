package supervisor

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// managerFixture installs a unit template the way ./sb install does
// (~/.config/systemd/user/statbus-upgrader@.service) and runs a Manager on it.
func managerFixture(t *testing.T, mode string) (*Manager, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "sm")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	// /usr/bin/test on Linux (the image), /bin/test on macOS.
	testPath, err := exec.LookPath("test")
	if err != nil {
		t.Fatal(err)
	}
	unitDir := filepath.Join(dir, ".config", "systemd", "user")
	if err := os.MkdirAll(unitDir, 0o755); err != nil {
		t.Fatal(err)
	}
	unit := strings.Join([]string{
		"[Unit]", "Description=StatBus Upgrader", "StartLimitIntervalSec=600", "StartLimitBurst=5",
		"[Service]", "Type=notify", "WorkingDirectory=%h",
		"ExecStartPre=" + testPath + " \"%i\" = \"%u\"",
		"ExecStart=" + self,
		"Restart=always", "RestartSec=1", "RestartForceExitStatus=42", "SuccessExitStatus=42",
		"RestartPreventExitStatus=76 78",
		"Environment=SUPERVISOR_HELPER=" + mode,
		"WatchdogSec=120", "TimeoutStartSec=10", "TimeoutStopSec=2",
		"StandardOutput=journal", "StandardError=journal", "SyslogIdentifier=statbus-upgrader-%i",
		"[Install]", "WantedBy=default.target",
	}, "\n")
	if err := os.WriteFile(filepath.Join(unitDir, "statbus-upgrader@.service"), []byte(unit), 0o644); err != nil {
		t.Fatal(err)
	}
	j, err := OpenJournal(filepath.Join(dir, "journal"), 0, nil)
	if err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(dir, "notify")
	m := NewManager(unitDir, Specifiers{Home: dir, User: "statbus"}, j, sock, os.Environ())
	conn, err := ListenNotify(sock, m.Notify)
	if err != nil {
		t.Fatal(err)
	}
	managers.Store(m, struct{}{})
	reapAll()
	t.Cleanup(func() {
		m.StopAll()
		managers.Delete(m)
		_ = conn.Close()
		_ = j.Close()
	})
	return m, unitDir
}

func journalText(m *Manager) string {
	recs, _ := ReadJournal(m.Journal.Path, nil)
	var b strings.Builder
	for _, r := range recs {
		b.WriteString(r.Identifier + ": " + r.Message + "\n")
	}
	return b.String()
}

func run(m *Manager, args ...string) (string, string, int) {
	var out, errb bytes.Buffer
	code := m.Systemctl(args, &out, &errb)
	return out.String(), errb.String(), code
}

const instance = "statbus-upgrader@statbus.service"

// The calls ./sb install and sb upgrader make, in their order, with the
// answers systemctl gives: enable, start, the state probes, then the
// install's takedown (mask --runtime, kill SIGKILL, stop, reset-failed,
// unmask --runtime) and the start that follows.
func TestSystemctlSurfaceSbUses(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")

	if out, _, code := run(m, "--user", "is-enabled", instance); code != 1 || out != "disabled\n" {
		t.Fatalf("is-enabled before enable: %q %d", out, code)
	}
	if _, errs, code := run(m, "--user", "daemon-reload"); code != 0 {
		t.Fatalf("daemon-reload: %s", errs)
	}
	if _, errs, code := run(m, "--user", "enable", instance); code != 0 || !strings.Contains(errs, "Created symlink") {
		t.Fatalf("enable: %q %d", errs, code)
	}
	if _, err := os.Lstat(filepath.Join(unitDir, "default.target.wants", instance)); err != nil {
		t.Fatalf("enable left no wants link: %v", err)
	}
	if _, _, code := run(m, "--user", "is-enabled", "--quiet", instance); code != 0 {
		t.Fatalf("is-enabled --quiet after enable: %d", code)
	}
	if _, errs, code := run(m, "--user", "start", instance); code != 0 {
		t.Fatalf("start: %s\njournal:\n%s", errs, journalText(m))
	}
	if out, _, code := run(m, "--user", "is-active", instance); code != 0 || out != "active\n" {
		t.Fatalf("is-active: %q %d", out, code)
	}
	out, _, _ := run(m, "--user", "show", instance, "--property=LoadState", "--property=ActiveState")
	if out != "LoadState=loaded\nActiveState=active\n" {
		t.Fatalf("show LoadState ActiveState: %q", out)
	}
	if out, _, _ := run(m, "--user", "show", instance, "-p", "NRestarts", "--value"); out != "0\n" {
		t.Fatalf("show NRestarts: %q", out)
	}
	if out, _, _ := run(m, "--user", "show", instance, "-p", "MainPID", "--value"); out == "0\n" {
		t.Fatalf("show MainPID of a running unit: %q", out)
	}

	// sb install's takedown of a live upgrader (install_upgrade.go).
	for _, args := range [][]string{
		{"--user", "mask", "--runtime", instance},
		{"--user", "kill", "--signal=SIGKILL", instance},
	} {
		if _, errs, code := run(m, args...); code != 0 {
			t.Fatalf("%v: %s", args, errs)
		}
	}
	deadline := time.Now().Add(10 * time.Second)
	for {
		if out, _, _ := run(m, "--user", "is-active", instance); out == "failed\n" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the killed masked unit did not end failed")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if out, _, _ := run(m, "--user", "show", instance, "--property=ActiveState", "--property=Result"); out != "ActiveState=failed\nResult=signal\n" {
		t.Fatalf("after kill: %q", out)
	}
	if _, errs, code := run(m, "--user", "start", instance); code != 1 || !strings.Contains(errs, "is masked") {
		t.Fatalf("start while masked: %q %d", errs, code)
	}
	for _, args := range [][]string{
		{"--user", "stop", instance},
		{"--user", "reset-failed", instance},
		{"--user", "unmask", "--runtime", instance},
	} {
		if _, errs, code := run(m, args...); code != 0 {
			t.Fatalf("%v: %s", args, errs)
		}
	}
	if out, _, code := run(m, "--user", "is-active", instance); code != 3 || out != "inactive\n" {
		t.Fatalf("after takedown: %q %d", out, code)
	}
	if _, errs, code := run(m, "--user", "start", "--no-block", instance); code != 0 {
		t.Fatalf("start --no-block: %s", errs)
	}
}

// Without --user, systemctl in a container reaches no system manager, as
// it reaches none in the pod.
func TestSystemctlRequiresUser(t *testing.T) {
	m, _ := managerFixture(t, "ready-sleep")
	if _, errs, code := run(m, "is-active", instance); code != 1 || !strings.Contains(errs, "has not been booted with systemd") {
		t.Fatalf("%q %d", errs, code)
	}
}

// A unit that does not exist (the legacy statbus-upgrade@ unit on a new
// box) answers as systemd does: not-found, inactive.
func TestSystemctlUnknownUnit(t *testing.T) {
	m, _ := managerFixture(t, "ready-sleep")
	legacy := "statbus-upgrade@statbus.service"
	if out, _, _ := run(m, "--user", "show", legacy, "-p", "LoadState", "--value"); out != "not-found\n" {
		t.Fatalf("LoadState: %q", out)
	}
	if out, _, code := run(m, "--user", "is-active", legacy); code != 3 || out != "inactive\n" {
		t.Fatalf("is-active: %q %d", out, code)
	}
	if _, _, code := run(m, "--user", "start", legacy); code != 5 {
		t.Fatalf("start of an unknown unit: %d, want 5", code)
	}
	if _, errs, code := run(m, "--user", "frobnicate", instance); code != 1 || !strings.Contains(errs, "frobnicate") {
		t.Fatalf("unknown verb: %q %d", errs, code)
	}
}

// Boot starts the enabled unit, as the user manager does with linger.
func TestBootStartsEnabled(t *testing.T) {
	m, _ := managerFixture(t, "ready-sleep")
	if _, errs, code := run(m, "--user", "enable", instance); code != 0 {
		t.Fatal(errs)
	}
	m.Boot()
	deadline := time.Now().Add(10 * time.Second)
	for {
		if out, _, _ := run(m, "--user", "is-active", instance); out == "active\n" {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("boot did not start the enabled unit\njournal:\n%s", journalText(m))
		}
		time.Sleep(20 * time.Millisecond)
	}
}
