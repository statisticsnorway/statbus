package supervisor

import (
	"errors"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// The test binary is also the unit's program: with SUPERVISOR_HELPER set it
// acts out one behaviour of `sb upgrader run` and exits.
func TestMain(m *testing.M) {
	if mode := os.Getenv("SUPERVISOR_HELPER"); mode != "" {
		helper(mode)
		return
	}
	os.Exit(m.Run())
}

func notify(msg string) {
	c, err := net.Dial("unixgram", os.Getenv("NOTIFY_SOCKET"))
	if err != nil {
		fmt.Println("notify:", err)
		os.Exit(99)
	}
	_, _ = c.Write([]byte(msg))
	_ = c.Close()
}

func helper(mode string) {
	arg := os.Getenv("SUPERVISOR_ARG")
	switch mode {
	case "ready-sleep":
		fmt.Println("helper ready")
		notify("READY=1")
		for {
			notify("WATCHDOG=1")
			time.Sleep(50 * time.Millisecond)
		}
	case "exit":
		n, _ := strconv.Atoi(arg)
		os.Exit(n)
	case "noready":
		time.Sleep(time.Hour)
	case "ready-no-watchdog":
		notify("READY=1")
		time.Sleep(time.Hour)
	case "ready-ignore-term":
		signal.Ignore(syscall.SIGTERM)
		notify("READY=1")
		time.Sleep(time.Hour)
	case "exit42-once":
		// The handover: the first run exits 42, the next one runs.
		if _, err := os.Stat(arg); err != nil {
			_ = os.WriteFile(arg, nil, 0o644)
			notify("READY=1")
			os.Exit(42)
		}
		notify("READY=1")
		time.Sleep(time.Hour)
	case "ready-spawn":
		// A long child in the unit's process group, as rsync is for sb.
		p, err := os.StartProcess("/bin/sleep", []string{"sleep", "3600"}, &os.ProcAttr{})
		if err != nil {
			os.Exit(98)
		}
		_ = os.WriteFile(arg, []byte(strconv.Itoa(p.Pid)), 0o644)
		notify("READY=1")
		time.Sleep(time.Hour)
	}
	os.Exit(97)
}

// One reaper for the test process, as the supervisor has one: wait4(-1)
// reaps every child, so each status goes to the service that started it.
var (
	reaperOnce sync.Once
	services   sync.Map // *Service -> struct{}
	managers   sync.Map // *Manager -> struct{}
)

func reapAll() {
	reaperOnce.Do(func() {
		go Reap(make(chan struct{}), func(pid int, ws syscall.WaitStatus) {
			claimed := false
			services.Range(func(k, _ any) bool { claimed = k.(*Service).Reap(pid, ws); return !claimed })
			if !claimed {
				managers.Range(func(k, _ any) bool { k.(*Manager).Reap(pid, ws); return true })
			}
		})
	})
}

type fixture struct {
	t   *testing.T
	dir string
	svc *Service
}

func newFixture(t *testing.T, mode, arg string, edit func(*Unit)) *fixture {
	t.Helper()
	// Unix socket paths are short; t.TempDir() is too long on macOS.
	dir, err := os.MkdirTemp("/tmp", "sv")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	u := &Unit{
		Name: "statbus-upgrader@test.service", Type: "notify", Restart: "no",
		ExecStart: []string{self}, WorkingDirectory: dir,
		RestartSec: 20 * time.Millisecond, StartLimitInterval: 10 * time.Second, StartLimitBurst: 5,
		TimeoutStartSec: 5 * time.Second, TimeoutStopSec: 2 * time.Second,
		Environment:              []string{"SUPERVISOR_HELPER=" + mode, "SUPERVISOR_ARG=" + arg},
		RestartForceExitStatus:   map[int]bool{42: true},
		SuccessExitStatus:        map[int]bool{42: true},
		RestartPreventExitStatus: map[int]bool{76: true, 78: true},
	}
	if edit != nil {
		edit(u)
	}
	j, err := OpenJournal(filepath.Join(dir, "journal"), 0, nil)
	if err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(dir, "notify")
	svc := NewService(u, j, sock, os.Environ())
	conn, err := ListenNotify(sock, svc.Notify)
	if err != nil {
		t.Fatal(err)
	}
	f := &fixture{t: t, dir: dir, svc: svc}
	services.Store(svc, struct{}{})
	reapAll()
	t.Cleanup(func() {
		svc.Stop(false)
		services.Delete(svc)
		_ = conn.Close()
		_ = j.Close()
	})
	return f
}

// waitFor polls cond for up to 10 s.
func (f *fixture) waitFor(what string, cond func(Props) bool) Props {
	f.t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		p := f.svc.Props()
		if cond(p) {
			return p
		}
		if time.Now().After(deadline) {
			f.t.Fatalf("%s: not reached; props %+v\njournal:\n%s", what, p, f.journal())
		}
		time.Sleep(20 * time.Millisecond)
	}
}

func (f *fixture) journal() string {
	recs, _ := ReadJournal(filepath.Join(f.dir, "journal"), nil)
	var b strings.Builder
	for _, r := range recs {
		fmt.Fprintf(&b, "%s[%d]: %s\n", r.Identifier, r.PID, r.Message)
	}
	return b.String()
}

// Type=notify: start returns once READY=1 arrives; stop ends the unit
// inactive with Result=success.
func TestStartReadyStop(t *testing.T) {
	f := newFixture(t, "ready-sleep", "", nil)
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	p := f.svc.Props()
	if p.ActiveState != StateActive || p.MainPID == 0 {
		t.Fatalf("after start: %+v", p)
	}
	f.svc.Stop(false)
	p = f.svc.Props()
	if p.ActiveState != StateInactive || p.Result != ResultSuccess || p.MainPID != 0 {
		t.Fatalf("after stop: %+v", p)
	}
	if !strings.Contains(f.journal(), "helper ready") {
		t.Errorf("the unit's output is not in the journal:\n%s", f.journal())
	}
}

// Exit 42 is a success that forces a restart (the binary-swap handover):
// the unit comes back active with NRestarts=1.
func TestExit42Restarts(t *testing.T) {
	f := newFixture(t, "exit42-once", "", nil)
	f.svc.unit.Environment[1] = "SUPERVISOR_ARG=" + filepath.Join(f.dir, "swapped")
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	p := f.waitFor("restarted after exit 42", func(p Props) bool { return p.NRestarts == 1 && p.ActiveState == StateActive })
	if p.Result != ResultSuccess {
		t.Errorf("Result=%s, want success", p.Result)
	}
}

// Restart=always does not restart on RestartPreventExitStatus (76, 78): the
// unit fails with exit-code.
func TestPreventedExitFails(t *testing.T) {
	f := newFixture(t, "exit", "76", func(u *Unit) { u.Restart = "always"; u.Type = "simple" })
	_ = f.svc.Start(false)
	p := f.waitFor("failed", func(p Props) bool { return p.ActiveState == StateFailed })
	if p.Result != ResultExitCode || p.NRestarts != 0 || p.ExecMainStatus != 76 {
		t.Errorf("props %+v, want exit-code, no restart, status 76", p)
	}
}

// Type=notify without READY=1 within TimeoutStartSec fails the start with
// Result=timeout.
func TestStartTimeout(t *testing.T) {
	f := newFixture(t, "noready", "", func(u *Unit) { u.TimeoutStartSec = 300 * time.Millisecond })
	if err := f.svc.Start(false); err == nil {
		t.Fatal("start succeeded without READY=1")
	}
	p := f.waitFor("failed", func(p Props) bool { return p.ActiveState == StateFailed })
	if p.Result != ResultTimeout {
		t.Errorf("Result=%s, want timeout", p.Result)
	}
}

// No WATCHDOG=1 within WatchdogSec ends the main process (SIGABRT) with
// Result=watchdog, and Restart=always schedules a restart.
func TestWatchdog(t *testing.T) {
	f := newFixture(t, "ready-no-watchdog", "", func(u *Unit) {
		u.WatchdogSec = 300 * time.Millisecond
		u.Restart = "always"
		u.RestartSec = time.Hour
	})
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	p := f.waitFor("restart scheduled after the watchdog", func(p Props) bool { return p.SubState == "auto-restart" })
	if p.Result != ResultWatchdog || p.NRestarts != 1 {
		t.Errorf("props %+v, want Result=watchdog, NRestarts=1", p)
	}
	if !strings.Contains(f.journal(), "Watchdog timeout") {
		t.Errorf("journal lacks the watchdog line:\n%s", f.journal())
	}
}

// More than StartLimitBurst starts within the interval fail the unit with
// start-limit-hit; a manual start is refused until reset-failed.
func TestStartLimit(t *testing.T) {
	f := newFixture(t, "exit", "1", func(u *Unit) {
		u.Type = "simple"
		u.Restart = "always"
		u.StartLimitBurst = 3
	})
	_ = f.svc.Start(false)
	p := f.waitFor("start limit hit", func(p Props) bool { return p.ActiveState == StateFailed })
	if p.Result != ResultStartLimitHit || p.NRestarts != 3 {
		t.Fatalf("props %+v, want start-limit-hit after 3 restarts", p)
	}
	if err := f.svc.Start(false); !errors.Is(err, ErrStartLimit) {
		t.Fatalf("manual start: %v, want the start limit", err)
	}
	f.svc.ResetFailed()
	if p := f.svc.Props(); p.ActiveState != StateInactive || p.NRestarts != 0 {
		t.Fatalf("after reset-failed: %+v", p)
	}
}

// A masked unit does not start, and a killed masked unit is not restarted:
// what sb install relies on to take the upgrader down (mask --runtime, kill
// SIGKILL, stop, reset-failed, unmask).
func TestMaskKillStopUnmask(t *testing.T) {
	f := newFixture(t, "ready-sleep", "", func(u *Unit) { u.Restart = "always" })
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	f.svc.SetMasked(true)
	if err := f.svc.Kill(syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	p := f.waitFor("failed, not restarted", func(p Props) bool { return p.ActiveState == StateFailed })
	if p.NRestarts != 0 || p.Result != ResultSignal {
		t.Errorf("props %+v, want signal and no restart", p)
	}
	if err := f.svc.Start(false); !errors.Is(err, ErrMasked) {
		t.Fatalf("start while masked: %v", err)
	}
	f.svc.Stop(false)
	f.svc.ResetFailed()
	f.svc.SetMasked(false)
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
}

// Stop sends SIGTERM to the unit's process group and SIGKILL after
// TimeoutStopSec: a process that ignores SIGTERM is killed, and a child of
// the main process does not outlive the unit.
func TestStopEscalatesAndKillsGroup(t *testing.T) {
	f := newFixture(t, "ready-ignore-term", "", func(u *Unit) { u.TimeoutStopSec = 300 * time.Millisecond })
	if err := f.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	f.svc.Stop(false)
	if d := time.Since(start); d < 300*time.Millisecond {
		t.Errorf("stop took %s, before TimeoutStopSec", d)
	}
	if p := f.svc.Props(); p.ActiveState != StateInactive {
		t.Errorf("after stop: %+v", p)
	}

	g := newFixture(t, "ready-spawn", "", nil)
	pidFile := filepath.Join(g.dir, "child")
	g.svc.unit.Environment[1] = "SUPERVISOR_ARG=" + pidFile
	if err := g.svc.Start(false); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(pidFile)
	if err != nil {
		t.Fatal(err)
	}
	child, _ := strconv.Atoi(string(raw))
	g.svc.Stop(false)
	deadline := time.Now().Add(5 * time.Second)
	for syscall.Kill(child, 0) == nil {
		if time.Now().After(deadline) {
			t.Fatalf("child %d of the unit still runs after stop", child)
		}
		time.Sleep(20 * time.Millisecond)
	}
}
