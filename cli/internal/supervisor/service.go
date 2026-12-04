package supervisor

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"strings"
	"sync"
	"syscall"
	"time"
)

// The states systemd reports for a unit (ActiveState), and the results
// (Result) the supervisor sets.
const (
	StateInactive     = "inactive"
	StateActivating   = "activating"
	StateActive       = "active"
	StateDeactivating = "deactivating"
	StateFailed       = "failed"

	ResultSuccess       = "success"
	ResultExitCode      = "exit-code"
	ResultSignal        = "signal"
	ResultTimeout       = "timeout"
	ResultWatchdog      = "watchdog"
	ResultStartLimitHit = "start-limit-hit"
)

// ErrMasked, ErrStartLimit: a start the unit's state refuses, with systemctl's
// wording.
var (
	ErrMasked     = errors.New("unit is masked")
	ErrStartLimit = errors.New("start of the service was attempted too often")
)

// Service runs one unit as systemd runs a service: ExecStartPre, then
// ExecStart in its own process group with NOTIFY_SOCKET, the start timeout
// for Type=notify, the watchdog, the restart policy with RestartSec, the
// start limit, and stop with SIGTERM then SIGKILL after TimeoutStopSec.
// Every process it starts is reaped by Reap, which the supervisor's SIGCHLD
// loop calls (as PID 1 it reaps orphans too).
type Service struct {
	Journal *Journal
	// NotifySocket is the path the child gets as NOTIFY_SOCKET; the
	// supervisor's listener delivers its messages through Notify.
	NotifySocket string
	// Env is the environment the child starts from (the unit's Environment
	// and NOTIFY_SOCKET are added).
	Env []string

	mu        sync.Mutex
	unit      *Unit
	state     string
	sub       string
	result    string
	masked    bool
	nRestarts int
	starts    []time.Time
	mainPID   int
	pgid      int
	exitCode  int
	exitSig   syscall.Signal

	waiters  map[int]chan syscall.WaitStatus // pid -> its reaped status
	events   chan event
	running  bool          // a run loop owns the unit
	stopReq  bool          // a stop was asked for; the loop ends after it
	loopDone chan struct{} // closed when the current run loop ends
	settled  chan struct{} // closed when the current start job is done
}

type eventKind int

const (
	evReady eventKind = iota
	evWatchdog
	evStop
)

type event struct {
	kind eventKind
	pid  int
}

// NewService returns the service of a loaded unit, inactive.
func NewService(u *Unit, j *Journal, notifySocket string, env []string) *Service {
	return &Service{
		Journal: j, NotifySocket: notifySocket, Env: env,
		unit: u, state: StateInactive, sub: "dead", result: ResultSuccess,
		waiters: map[int]chan syscall.WaitStatus{},
		events:  make(chan event, 16),
	}
}

// Unit returns the loaded unit.
func (s *Service) Unit() *Unit {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.unit
}

// Reload replaces the unit's settings (daemon-reload); a running process
// keeps running and the next start uses them.
func (s *Service) Reload(u *Unit) {
	s.mu.Lock()
	s.unit = u
	s.mu.Unlock()
}

// Props is the unit's state as systemctl show reports it.
type Props struct {
	ActiveState    string
	SubState       string
	Result         string
	NRestarts      int
	MainPID        int
	ExecMainStatus int
}

// Props returns the current state.
func (s *Service) Props() Props {
	s.mu.Lock()
	defer s.mu.Unlock()
	return Props{s.state, s.sub, s.result, s.nRestarts, s.mainPID, s.exitCode}
}

// Start starts the unit unless it runs already and, unless noBlock, waits
// until the start job is done: active, or failed with the reason. A manual
// start resets NRestarts, as systemd's does.
func (s *Service) Start(noBlock bool) error {
	s.mu.Lock()
	if s.masked {
		s.mu.Unlock()
		return ErrMasked
	}
	if s.running {
		settled := s.settled
		s.mu.Unlock()
		if !noBlock {
			<-settled
		}
		return s.startOutcome()
	}
	if !s.withinStartLimit(time.Now()) {
		s.setState(StateFailed, "failed", ResultStartLimitHit)
		s.mu.Unlock()
		return ErrStartLimit
	}
	s.nRestarts = 0
	s.running = true
	s.stopReq = false
	s.loopDone = make(chan struct{})
	s.settled = make(chan struct{})
	settled := s.settled
	s.drainEvents()
	s.mu.Unlock()
	go s.loop()
	if noBlock {
		return nil
	}
	<-settled
	return s.startOutcome()
}

func (s *Service) startOutcome() error {
	p := s.Props()
	switch p.ActiveState {
	case StateActive:
		return nil
	case StateFailed:
		if p.Result == ResultStartLimitHit {
			return ErrStartLimit
		}
		return fmt.Errorf("the control process exited with error (Result=%s)", p.Result)
	}
	// Restarting after a failed attempt (activating auto-restart): the start
	// job failed, as systemctl start reports it.
	return fmt.Errorf("the service failed to start (Result=%s, %s)", p.Result, p.SubState)
}

// Stop stops the unit and waits until it is stopped: SIGTERM to its process
// group, SIGKILL after TimeoutStopSec. A failed unit stays failed.
func (s *Service) Stop(noBlock bool) {
	s.mu.Lock()
	if !s.running {
		s.mu.Unlock()
		return
	}
	s.stopReq = true
	done := s.loopDone
	s.mu.Unlock()
	s.events <- event{kind: evStop}
	if !noBlock {
		<-done
	}
}

// Kill sends sig to every process of the unit (systemctl kill).
func (s *Service) Kill(sig syscall.Signal) error {
	s.mu.Lock()
	pgid := s.pgid
	s.mu.Unlock()
	if pgid == 0 {
		return fmt.Errorf("no process to kill")
	}
	if err := syscall.Kill(-pgid, sig); err != nil && !errors.Is(err, syscall.ESRCH) {
		return err
	}
	return nil
}

// SetMasked masks or unmasks the unit (runtime only: the supervisor's own
// restart, like a reboot, clears it). A masked unit does not start, by
// request or by its restart policy.
func (s *Service) SetMasked(on bool) {
	s.mu.Lock()
	s.masked = on
	s.mu.Unlock()
}

// Masked reports the mask.
func (s *Service) Masked() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.masked
}

// ResetFailed leaves the failed state, clears the start-limit history and
// resets NRestarts (systemd >= 244), on a running unit too.
func (s *Service) ResetFailed() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.starts = nil
	s.nRestarts = 0
	if s.state == StateFailed {
		s.setState(StateInactive, "dead", ResultSuccess)
	}
}

// Notify takes one notify message from pid (READY=1, WATCHDOG=1, ...).
// Only the main process may notify (NotifyAccess=main).
func (s *Service) Notify(pid int, msg string) {
	s.mu.Lock()
	main := s.mainPID
	s.mu.Unlock()
	if pid != 0 && pid != main {
		s.logf("Got notification message from PID %d, but reception only permitted for main PID %d", pid, main)
		return
	}
	for _, line := range strings.Split(msg, "\n") {
		switch line {
		case "READY=1":
			s.events <- event{kind: evReady, pid: main}
		case "WATCHDOG=1":
			// A keep-alive dropped while the queue is full changes nothing:
			// the next one resets the watchdog.
			select {
			case s.events <- event{kind: evWatchdog, pid: main}:
			default:
			}
		}
	}
}

// Reap hands a reaped child's status to whoever waits for it; the
// supervisor's SIGCHLD loop calls it for every pid wait4 returns.
func (s *Service) Reap(pid int, ws syscall.WaitStatus) bool {
	s.mu.Lock()
	ch, ok := s.waiters[pid]
	delete(s.waiters, pid)
	s.mu.Unlock()
	if ok {
		ch <- ws
	}
	return ok
}

// withinStartLimit records a start at now and reports whether it is within
// StartLimitBurst starts per StartLimitInterval. Called with mu held.
func (s *Service) withinStartLimit(now time.Time) bool {
	keep := s.starts[:0]
	for _, t := range s.starts {
		if now.Sub(t) < s.unit.StartLimitInterval {
			keep = append(keep, t)
		}
	}
	s.starts = append(keep, now)
	return s.unit.StartLimitBurst <= 0 || len(s.starts) <= s.unit.StartLimitBurst
}

func (s *Service) setState(state, sub, result string) {
	s.state, s.sub = state, sub
	if result != "" {
		s.result = result
	}
}

func (s *Service) drainEvents() {
	for {
		select {
		case <-s.events:
		default:
			return
		}
	}
}

func (s *Service) logf(format string, a ...any) {
	s.Journal.Supervisor(s.unit.Name, fmt.Sprintf(format, a...))
}

// settle marks the start job done once (active, failed, or given up).
func (s *Service) settle() {
	select {
	case <-s.settled:
	default:
		close(s.settled)
	}
}

// loop runs the unit until it stops for good: each pass is one start
// (ExecStartPre, ExecStart, the wait), then the restart decision.
func (s *Service) loop() {
	defer func() {
		s.mu.Lock()
		s.running = false
		s.mainPID, s.pgid = 0, 0
		s.settle()
		close(s.loopDone)
		s.mu.Unlock()
	}()
	first := true
	for {
		s.mu.Lock()
		u := s.unit
		if !first && !s.withinStartLimit(time.Now()) {
			s.setState(StateFailed, "failed", ResultStartLimitHit)
			s.mu.Unlock()
			s.logf("Start request repeated too quickly.")
			s.logf("Failed with result 'start-limit-hit'.")
			return
		}
		first = false
		s.setState(StateActivating, "start-pre", ResultSuccess)
		s.mu.Unlock()
		s.logf("Starting %s...", describe(u))

		result, code, sig, stopped := s.runOnce(u)

		s.mu.Lock()
		s.exitCode, s.exitSig = code, sig
		s.mainPID, s.pgid = 0, 0
		if stopped || s.stopReq {
			if s.state != StateFailed {
				s.setState(StateInactive, "dead", ResultSuccess)
			}
			s.mu.Unlock()
			s.logf("Stopped %s.", describe(u))
			return
		}
		clean := result == ResultSuccess
		restart := u.RestartForceExitStatus[code] && sig == 0 ||
			(u.Restart == "always" || u.Restart == "on-failure" && !clean) && !(sig == 0 && u.RestartPreventExitStatus[code])
		if !restart || s.masked {
			if clean {
				s.setState(StateInactive, "dead", result)
			} else {
				s.setState(StateFailed, "failed", result)
				s.logf("Failed with result '%s'.", result)
			}
			if restart && s.masked {
				s.setState(StateFailed, "failed", result)
				s.logf("Not restarting: the unit is masked.")
			}
			s.mu.Unlock()
			return
		}
		s.nRestarts++
		s.setState(StateActivating, "auto-restart", result)
		// A start job still waiting has failed: systemctl start returns.
		s.settle()
		n := s.nRestarts
		s.mu.Unlock()
		if !clean {
			s.logf("Failed with result '%s'.", result)
		}
		s.logf("Scheduled restart job, restart counter is at %d.", n)
		if s.waitOrStop(u.RestartSec) {
			s.mu.Lock()
			s.setState(StateInactive, "dead", ResultSuccess)
			s.mu.Unlock()
			s.logf("Stopped %s.", describe(u))
			return
		}
		s.mu.Lock()
		if s.masked {
			s.setState(StateFailed, "failed", result)
			s.mu.Unlock()
			s.logf("Not restarting: the unit is masked.")
			return
		}
		s.mu.Unlock()
	}
}

// waitOrStop waits d, returning true early when a stop is asked for.
func (s *Service) waitOrStop(d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	for {
		select {
		case <-t.C:
			return false
		case ev := <-s.events:
			if ev.kind == evStop {
				return true
			}
		}
	}
}

func describe(u *Unit) string {
	if u.Description != "" {
		return u.Description
	}
	return u.Name
}

// runOnce runs ExecStartPre and ExecStart once. It returns the result, the
// main process's exit status or signal, and whether a stop request ended it.
func (s *Service) runOnce(u *Unit) (result string, code int, sig syscall.Signal, stopped bool) {
	for _, pre := range u.ExecStartPre {
		p, done, err := s.spawn(u, pre, false)
		if err != nil {
			s.logf("Failed to run start-pre %q: %v", pre[0], err)
			return ResultExitCode, 203, 0, false
		}
		ws, stopped, _ := s.waitProcess(u, p, done, nil, nil)
		if stopped {
			return ResultSuccess, 0, 0, true
		}
		if code, sig := status(ws); code != 0 || sig != 0 {
			s.logf("Control process exited, code=%s, status=%s", codeWord(sig), statusWord(code, sig))
			return ResultExitCode, code, sig, false
		}
	}

	p, done, err := s.spawn(u, u.ExecStart, true)
	if err != nil {
		s.logf("Failed to execute %s: %v", u.ExecStart[0], err)
		return ResultExitCode, 203, 0, false
	}
	s.mu.Lock()
	if u.Type == "notify" {
		s.setState(StateActivating, "start", "")
	} else {
		s.setState(StateActive, "running", "")
		s.settle()
	}
	s.mu.Unlock()

	var startDeadline <-chan time.Time
	if u.Type == "notify" && u.TimeoutStartSec > 0 {
		t := time.NewTimer(u.TimeoutStartSec)
		defer t.Stop()
		startDeadline = t.C
	}
	var watchdog *time.Timer
	if u.WatchdogSec > 0 {
		watchdog = time.NewTimer(u.WatchdogSec)
		defer watchdog.Stop()
	}
	ws, stopped, reason := s.waitProcess(u, p, done, startDeadline, watchdog)
	if stopped {
		return ResultSuccess, 0, 0, true
	}
	code, sig = status(ws)
	switch {
	case reason != "":
		result = reason
	case sig != 0:
		result = ResultSignal
	case code == 0 || u.SuccessExitStatus[code]:
		result = ResultSuccess
	default:
		result = ResultExitCode
	}
	s.logf("Main process exited, code=%s, status=%s", codeWord(sig), statusWord(code, sig))
	return result, code, sig, false
}

// waitProcess waits for the process to exit, acting on the start deadline,
// the watchdog and a stop request on the way. After the main process exits
// the rest of its process group is stopped, as systemd stops the unit's
// control group. reason is ResultTimeout or ResultWatchdog when the
// supervisor ended the process for that.
func (s *Service) waitProcess(u *Unit, p *os.Process, done chan syscall.WaitStatus, startDeadline <-chan time.Time, watchdog *time.Timer) (ws syscall.WaitStatus, stopped bool, reason string) {
	var wd <-chan time.Time
	if watchdog != nil {
		wd = watchdog.C
	}
	for {
		select {
		case ws := <-done:
			s.killGroup(u, p.Pid)
			return ws, false, ""
		case ev := <-s.events:
			switch ev.kind {
			case evStop:
				s.mu.Lock()
				s.setState(StateDeactivating, "stop-sigterm", "")
				s.mu.Unlock()
				s.logf("Stopping %s...", describe(u))
				return s.terminate(u, p, done, syscall.SIGTERM), true, ""
			case evReady:
				s.mu.Lock()
				if s.state == StateActivating {
					s.setState(StateActive, "running", "")
					s.settle()
					s.mu.Unlock()
					startDeadline = nil
					s.logf("Started %s.", describe(u))
				} else {
					s.mu.Unlock()
				}
			case evWatchdog:
				if watchdog != nil {
					watchdog.Reset(u.WatchdogSec)
				}
			}
		case <-startDeadline:
			s.logf("Start operation timed out. Terminating.")
			return s.terminate(u, p, done, syscall.SIGTERM), false, ResultTimeout
		case <-wd:
			s.logf("Watchdog timeout (limit %s)!", u.WatchdogSec)
			// WatchdogSignal defaults to SIGABRT, sent to the main process;
			// TimeoutAbortSec defaults to TimeoutStopSec.
			return s.terminate(u, p, done, syscall.SIGABRT), false, ResultWatchdog
		}
	}
}

// terminate sends sig (SIGTERM to the whole group; SIGABRT to the main
// process for the watchdog) and SIGKILL to the group after TimeoutStopSec,
// and returns the main process's status.
func (s *Service) terminate(u *Unit, p *os.Process, done chan syscall.WaitStatus, sig syscall.Signal) syscall.WaitStatus {
	if sig == syscall.SIGABRT {
		_ = p.Signal(sig)
	} else {
		_ = syscall.Kill(-p.Pid, sig)
		_ = syscall.Kill(-p.Pid, syscall.SIGCONT)
	}
	t := time.NewTimer(u.TimeoutStopSec)
	defer t.Stop()
	select {
	case ws := <-done:
		s.killGroup(u, p.Pid)
		return ws
	case <-t.C:
		s.logf("State 'stop-sigterm' timed out. Killing.")
		_ = syscall.Kill(-p.Pid, syscall.SIGKILL)
		ws := <-done
		return ws
	}
}

// killGroup stops what is left of the process group after its leader
// exited: SIGTERM, then SIGKILL after TimeoutStopSec.
func (s *Service) killGroup(u *Unit, pgid int) {
	if syscall.Kill(-pgid, 0) != nil {
		return
	}
	_ = syscall.Kill(-pgid, syscall.SIGTERM)
	deadline := time.Now().Add(u.TimeoutStopSec)
	for time.Now().Before(deadline) {
		if syscall.Kill(-pgid, 0) != nil {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
	s.logf("Killing remaining processes of the unit.")
	_ = syscall.Kill(-pgid, syscall.SIGKILL)
}

// spawn starts argv in its own process group with the unit's environment
// and working directory, output to the journal. The caller receives the
// status on the returned channel when Reap is called for its pid.
func (s *Service) spawn(u *Unit, argv []string, main bool) (*os.Process, chan syscall.WaitStatus, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return nil, nil, err
	}
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = u.WorkingDirectory
	cmd.Env = append(append(append([]string{}, s.Env...), u.Environment...), "NOTIFY_SOCKET="+s.NotifySocket)
	cmd.Stdout, cmd.Stderr = w, w
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	done := make(chan syscall.WaitStatus, 1)
	// Hold the lock across Start so Reap cannot miss the pid.
	s.mu.Lock()
	err = cmd.Start()
	if err == nil {
		s.waiters[cmd.Process.Pid] = done
		if main {
			s.mainPID = cmd.Process.Pid
		}
		s.pgid = cmd.Process.Pid
	}
	s.mu.Unlock()
	_ = w.Close()
	if err != nil {
		_ = r.Close()
		return nil, nil, err
	}
	go s.copyOutput(u, cmd.Process.Pid, r)
	return cmd.Process, done, nil
}

func (s *Service) copyOutput(u *Unit, pid int, r io.ReadCloser) {
	defer r.Close()
	ident := u.SyslogIdentifier
	if ident == "" {
		ident = path.Base(u.ExecStart[0])
	}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	for sc.Scan() {
		s.Journal.Unit(u.Name, ident, pid, sc.Text())
	}
}

func status(ws syscall.WaitStatus) (int, syscall.Signal) {
	if ws.Signaled() {
		return 0, ws.Signal()
	}
	return ws.ExitStatus(), 0
}

func codeWord(sig syscall.Signal) string {
	if sig != 0 {
		return "killed"
	}
	return "exited"
}

func statusWord(code int, sig syscall.Signal) string {
	if sig != 0 {
		return strings.ToUpper(strings.TrimPrefix(fmt.Sprintf("%v", sig), "signal "))
	}
	if code == 0 {
		return "0/SUCCESS"
	}
	return fmt.Sprintf("%d/FAILURE", code)
}
