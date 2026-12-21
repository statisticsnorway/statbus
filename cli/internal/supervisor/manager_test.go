package supervisor

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"
)

// managerFixture installs a unit template the way ./sb install does
// (~/.config/statbus-upgrader/statbus-upgrader@.service) and runs a Manager
// on it.
func managerFixture(t *testing.T, mode string) (*Manager, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "sm")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	// /usr/bin/test on Linux (the image), /bin/test on macOS.
	testPath, err := exec.LookPath("test")
	if err != nil {
		t.Fatal(err)
	}
	unitDir := filepath.Join(dir, ".config", "statbus-upgrader")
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

const instance = "statbus-upgrader@statbus.service"

func state(t *testing.T, m *Manager, name string) State {
	t.Helper()
	st, err := m.State(name)
	if err != nil {
		t.Fatal(err)
	}
	return st
}

func waitActive(t *testing.T, m *Manager, want string) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for state(t, m, instance).ActiveState != want {
		if time.Now().After(deadline) {
			t.Fatalf("%s did not become %s\njournal:\n%s", instance, want, journalText(m))
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// The operations ./sb install and sb upgrader perform through
// UpgraderManager, in their order: enable, start, the state reads, then the
// install's takedown (hold, kill SIGKILL, stop, reset-failed, release) and
// the start that follows. Each is a call on the control socket, as sb makes
// it.
func TestOperationsSbUses(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")
	sock := filepath.Join(filepath.Dir(unitDir), "control")
	l, err := ServeControl(sock, m)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	c := Client{Path: sock}
	do := func(req Request) Reply {
		t.Helper()
		rep, err := c.Do(req)
		if err != nil {
			t.Fatalf("%s %s: %v\njournal:\n%s", req.Op, req.Unit, err, journalText(m))
		}
		return rep
	}
	get := func() State { return *do(Request{Op: OpState, Unit: instance}).State }

	if st := get(); st.LoadState != "loaded" || st.Enabled || st.ActiveState != StateInactive {
		t.Fatalf("before enable: %+v", st)
	}
	do(Request{Op: OpReload})
	do(Request{Op: OpEnable, Unit: instance})
	if _, err := os.Stat(filepath.Join(unitDir, "enabled", instance)); err != nil {
		t.Fatalf("enable left no mark: %v", err)
	}
	do(Request{Op: OpStart, Unit: instance})
	if st := get(); st.ActiveState != StateActive || !st.Enabled || st.NRestarts != 0 || st.MainPID == 0 {
		t.Fatalf("after start: %+v", st)
	}
	if lines := do(Request{Op: OpJournal, Unit: instance, Lines: 5}).Lines; len(lines) == 0 {
		t.Fatal("no journal lines for the running unit")
	}

	// sb install's takedown of a live upgrader (install_upgrade.go).
	do(Request{Op: OpHold, Unit: instance})
	do(Request{Op: OpKill, Unit: instance, Signal: int(syscall.SIGKILL)})
	waitActive(t, m, StateFailed)
	if st := get(); st.Result != ResultSignal || !st.Held {
		t.Fatalf("after kill: %+v", st)
	}
	if _, err := c.Do(Request{Op: OpStart, Unit: instance}); err == nil || !strings.Contains(err.Error(), "held") {
		t.Fatalf("start while held: %v", err)
	}
	do(Request{Op: OpStop, Unit: instance})
	do(Request{Op: OpResetFailed, Unit: instance})
	do(Request{Op: OpRelease, Unit: instance})
	if st := get(); st.ActiveState != StateInactive || st.Held {
		t.Fatalf("after takedown: %+v", st)
	}
	do(Request{Op: OpStart, Unit: instance, NoBlock: true})
	waitActive(t, m, StateActive)
	do(Request{Op: OpDisable, Unit: instance})
	if st := get(); st.Enabled {
		t.Fatalf("after disable: %+v", st)
	}
}

// A unit with no file (the legacy statbus-upgrade@ unit, which never exists
// in a pod) reads as not-found and inactive; operating it fails with
// ErrNotFound across the socket.
func TestUnknownUnit(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")
	legacy := "statbus-upgrade@statbus.service"
	if st := state(t, m, legacy); st.LoadState != "not-found" || st.ActiveState != StateInactive {
		t.Fatalf("%+v", st)
	}
	sock := filepath.Join(filepath.Dir(unitDir), "control")
	l, err := ServeControl(sock, m)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = l.Close() })
	if _, err := (Client{Path: sock}).Do(Request{Op: OpStart, Unit: legacy}); !errors.Is(err, ErrNotFound) {
		t.Fatalf("start of an unknown unit: %v", err)
	}
	if _, err := (Client{Path: sock}).Do(Request{Op: "frobnicate", Unit: instance}); err == nil || !strings.Contains(err.Error(), "frobnicate") {
		t.Fatalf("unknown operation: %v", err)
	}
}

// Boot starts the enabled unit, as a server's boot does.
func TestBootStartsEnabled(t *testing.T) {
	m, _ := managerFixture(t, "ready-sleep")
	if err := m.Enable(instance); err != nil {
		t.Fatal(err)
	}
	m.Boot()
	waitActive(t, m, StateActive)
}

// Run's commands are the supervisor's own children: their status arrives
// through Reap (as PID 1 reaps every child) and their output in the journal.
func TestRunOneOffCommand(t *testing.T) {
	m, _ := managerFixture(t, "ready-sleep")
	if err := m.Run("first-start", t.TempDir(), []string{"GREETING=hello"}, "/bin/sh", "-c", "echo $GREETING; exit 0"); err != nil {
		t.Fatal(err)
	}
	err := m.Run("first-start", t.TempDir(), nil, "/bin/sh", "-c", "echo failing; exit 3")
	if err == nil || !strings.Contains(err.Error(), "3/FAILURE") {
		t.Fatalf("exit 3: %v", err)
	}
	j := journalText(m)
	if !strings.Contains(j, "first-start: hello") || !strings.Contains(j, "first-start: failing") {
		t.Fatalf("journal:\n%s", j)
	}
}

// A unit's drop-ins (<unit>.d/*.conf, for an instance also its template's
// <prefix>@.service.d/) apply after the unit file in file-name order, as
// systemd applies them: the install-recovery harness arms a fault point
// with one (inject.conf: Environment=STATBUS_INJECT_AT=...), and the pod
// reads it the same way. A file of the same name in the instance's
// directory replaces the template's.
func TestDropInsApplyAfterTheUnitFile(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")
	write := func(dir, name, text string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Join(unitDir, dir), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(unitDir, dir, name), []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("statbus-upgrader@.service.d", "inject.conf", "[Service]\nEnvironment=STATBUS_INJECT_AT=from-template\nTimeoutStopSec=5s\n")
	write("statbus-upgrader@.service.d", "zz-later.conf", "[Service]\nEnvironment=LATER=yes\n")
	write("statbus-upgrader@.service.d", "ignored.txt", "not a unit file")
	write(instance+".d", "inject.conf", "[Service]\nEnvironment=STATBUS_INJECT_AT=from-instance\n")
	u, _, err := m.parse(instance)
	if err != nil {
		t.Fatal(err)
	}
	env := u.Environment
	if len(env) < 2 {
		t.Fatalf("Environment %q has no drop-in entries", env)
	}
	if got, want := env[len(env)-2:], []string{"STATBUS_INJECT_AT=from-instance", "LATER=yes"}; !reflect.DeepEqual(got, want) {
		t.Errorf("Environment ends %q, want %q (all: %q)", got, want, env)
	}
	if u.TimeoutStopSec != 2*time.Second {
		t.Errorf("TimeoutStopSec=%s, want the unit file's 2s: the instance's inject.conf replaces the template's, which set 5s", u.TimeoutStopSec)
	}
}

// A unit file from a later release may carry a directive this supervisor
// does not know. The server's unit file with one added loads, as systemd
// loads it: the key is journaled and ignored, and the rest reads as before.
func TestUnitFileWithAnUnknownKeyLoads(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")
	text, err := os.ReadFile(filepath.Join("..", "..", "..", "ops", "statbus-upgrader.service"))
	if err != nil {
		t.Fatal(err)
	}
	later := strings.Replace(string(text), "[Service]\n", "[Service]\nProtectSystem=strict\n", 1)
	if later == string(text) {
		t.Fatal("ops/statbus-upgrader.service has no [Service] line")
	}
	if err := os.WriteFile(filepath.Join(unitDir, "statbus-upgrader@.service"), []byte(later), 0o644); err != nil {
		t.Fatal(err)
	}
	u, _, err := m.parse(instance)
	if err != nil {
		t.Fatal(err)
	}
	if u.Type != "notify" || u.Restart != "always" {
		t.Errorf("Type=%s Restart=%s, want the file's notify always", u.Type, u.Restart)
	}
	if j := journalText(m); !strings.Contains(j, "[Service] ProtectSystem") {
		t.Errorf("the unknown key is not journaled:\n%s", j)
	}
}

// A section the supervisor does not know loads as systemd loads it: the
// section and its keys are journaled and ignored, the rest applies.
func TestUnitFileWithAnUnknownSectionLoads(t *testing.T) {
	m, unitDir := managerFixture(t, "ready-sleep")
	text, err := os.ReadFile(filepath.Join("..", "..", "..", "ops", "statbus-upgrader.service"))
	if err != nil {
		t.Fatal(err)
	}
	later := string(text) + "\n[X-Later]\nSomething=1\n"
	if err := os.WriteFile(filepath.Join(unitDir, "statbus-upgrader@.service"), []byte(later), 0o644); err != nil {
		t.Fatal(err)
	}
	u, _, err := m.parse(instance)
	if err != nil {
		t.Fatal(err)
	}
	if u.Type != "notify" || u.Restart != "always" {
		t.Errorf("Type=%s Restart=%s, want the file's notify always", u.Type, u.Restart)
	}
	if j := journalText(m); !strings.Contains(j, "[X-Later]") {
		t.Errorf("the unknown section is not journaled:\n%s", j)
	}
}
