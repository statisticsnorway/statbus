// Package upgradermanager is UpgraderManager: how sb manages the upgrader
// process on the host it runs on (doc/design/k8s-host-pod.md, owner
// decision 2026-12-04). A server's upgrader is the systemd user unit
// statbus-upgrader@<user>.service; the Kubernetes upgrader pod's is the same
// unit under the statbus-upgrader supervisor, which is not systemd and is
// reached on its own control socket. sb's install, repair, upgrade and
// status code call this interface and nothing else to install, start, stop,
// quiesce or read the upgrader.
//
// The methods name what sb needs. Their states use systemd's words (active,
// failed, not-found, MainPID, NRestarts), which the supervisor reports too,
// so both read alike.
package upgradermanager

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

// Manager manages the upgrader's unit.
type Manager interface {
	// Name says who manages the unit, for messages ("systemd", "the
	// statbus-upgrader supervisor").
	Name() string
	// UnitDir is where the unit file is installed.
	UnitDir() string
	// Reload makes the manager read changed unit files.
	Reload() error
	Enable(unit string) error
	Disable(unit string) error
	// Start starts the unit; without noBlock it returns once it is active
	// or has failed to start.
	Start(unit string, noBlock bool) error
	// Restart stops the unit if it runs and starts it, as Start.
	Restart(unit string, noBlock bool) error
	// Stop stops the unit and cancels a pending restart; without noBlock it
	// returns once the unit is stopped. The unit stopping itself passes
	// noBlock, or it would wait for its own end.
	Stop(unit string, noBlock bool) error
	// Kill sends SIGKILL to every process of the unit.
	Kill(unit string) error
	// ResetFailed clears the failed state and the restart count.
	ResetFailed(unit string) error
	// Hold keeps the unit from starting, by itself or by a restart, until
	// Release or the host's restart.
	Hold(unit string) error
	Release(unit string) error
	// ActiveState is active, activating, inactive, failed, ...; an error
	// only when it cannot be read.
	ActiveState(unit string) (string, error)
	// EnabledState is enabled, disabled, ...; an error only when it cannot
	// be read.
	EnabledState(unit string) (string, error)
	// Property reads one of LoadState, ActiveState, Result, MainPID,
	// NRestarts.
	Property(unit, name string) (string, error)
	// Journal is the unit's last lines of output.
	Journal(unit string, lines int) (string, error)
	// KeepAfterLogout keeps user's units running without a login session.
	KeepAfterLogout(user string) error
	// JournalCommand is what an operator runs to read the unit's output.
	JournalCommand(unit string) string
}

// ForThisHost is the manager of the host sb runs on: the supervisor in the
// statbus-upgrader pod (platform.InUpgraderPod), systemd elsewhere.
func ForThisHost() Manager { return ForThisHostWith(nil) }

// ForThisHostWith is ForThisHost with run as the server's systemctl runner
// (a test seam; nil runs systemctl).
func ForThisHostWith(run func(args ...string) (string, error)) Manager {
	if platform.InUpgraderPod() {
		return Supervisor{}
	}
	return Systemd{Run: run}
}

// Systemd manages the unit with the user's systemd. Run runs `systemctl
// --user <args>` and returns its combined output; nil runs systemctl.
type Systemd struct {
	Run func(args ...string) (string, error)
}

func (s Systemd) run(args ...string) (string, error) {
	if s.Run != nil {
		return s.Run(args...)
	}
	out, err := exec.Command("systemctl", append([]string{"--user"}, args...)...).CombinedOutput()
	return string(out), err
}

// do runs a command whose output only matters when it fails.
func (s Systemd) do(args ...string) error {
	out, err := s.run(args...)
	if err != nil {
		return fmt.Errorf("systemctl --user %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(out))
	}
	return nil
}

func (Systemd) Name() string { return "systemd" }

func (Systemd) UnitDir() string {
	return filepath.Join(os.Getenv("HOME"), ".config", "systemd", "user")
}

func (s Systemd) Reload() error             { return s.do("daemon-reload") }
func (s Systemd) Enable(unit string) error  { return s.do("enable", unit) }
func (s Systemd) Disable(unit string) error { return s.do("disable", unit) }
func (s Systemd) Stop(unit string, noBlock bool) error {
	return s.job("stop", unit, noBlock)
}
func (s Systemd) Kill(unit string) error { return s.do("kill", "--signal=SIGKILL", unit) }
func (s Systemd) ResetFailed(unit string) error {
	return s.do("reset-failed", unit)
}
func (s Systemd) Hold(unit string) error    { return s.do("mask", "--runtime", unit) }
func (s Systemd) Release(unit string) error { return s.do("unmask", "--runtime", unit) }

func (s Systemd) Start(unit string, noBlock bool) error   { return s.job("start", unit, noBlock) }
func (s Systemd) Restart(unit string, noBlock bool) error { return s.job("restart", unit, noBlock) }

func (s Systemd) job(verb, unit string, noBlock bool) error {
	if noBlock {
		return s.do("--no-block", verb, unit)
	}
	return s.do(verb, unit)
}

// ActiveState: systemctl is-active prints the state and exits non-zero for
// any state but active.
func (s Systemd) ActiveState(unit string) (string, error) {
	out, err := s.run("is-active", unit)
	if st := strings.TrimSpace(out); st != "" {
		return st, nil
	}
	return "", fmt.Errorf("systemctl --user is-active %s: %v", unit, err)
}

// EnabledState: systemctl is-enabled prints the state, whatever its exit
// status (0 also for static, alias, indirect, generated, transient and
// enabled-runtime); callers count only the word enabled.
func (s Systemd) EnabledState(unit string) (string, error) {
	out, err := s.run("is-enabled", unit)
	if st := strings.TrimSpace(out); st != "" && !strings.Contains(st, " ") {
		return st, nil
	}
	return "", fmt.Errorf("systemctl --user is-enabled %s: %v: %s", unit, err, strings.TrimSpace(out))
}

func (s Systemd) Property(unit, name string) (string, error) {
	out, err := s.run("show", unit, "-p", name, "--value")
	if err != nil {
		return "", fmt.Errorf("systemctl --user show %s -p %s: %w: %s", unit, name, err, strings.TrimSpace(out))
	}
	return strings.TrimSpace(out), nil
}

func (Systemd) Journal(unit string, lines int) (string, error) {
	args := []string{"--user", "-u", unit, "-n", strconv.Itoa(lines), "--no-pager"}
	out, err := exec.Command("journalctl", args...).CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("journalctl %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return strings.TrimSpace(string(out)), nil
}

func (Systemd) KeepAfterLogout(user string) error {
	out, err := exec.Command("loginctl", "enable-linger", user).CombinedOutput()
	if err != nil {
		return fmt.Errorf("loginctl enable-linger %s: %w: %s", user, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func (Systemd) JournalCommand(unit string) string {
	return "journalctl --user -u " + unit
}

// Supervisor manages the unit with the upgrader pod's supervisor, on its
// control socket (supervisor.ControlSocket unless Socket is set).
type Supervisor struct {
	Socket string
}

func (s Supervisor) client() supervisor.Client {
	if s.Socket != "" {
		return supervisor.Client{Path: s.Socket}
	}
	return supervisor.Client{Path: supervisor.ControlSocket()}
}

func (s Supervisor) do(op, unit string) error {
	_, err := s.client().Do(supervisor.Request{Op: op, Unit: unit})
	return err
}

func (Supervisor) Name() string    { return "the statbus-upgrader supervisor" }
func (Supervisor) UnitDir() string { return supervisor.UnitDir() }

func (s Supervisor) Reload() error             { return s.do(supervisor.OpReload, "") }
func (s Supervisor) Enable(unit string) error  { return s.do(supervisor.OpEnable, unit) }
func (s Supervisor) Disable(unit string) error { return s.do(supervisor.OpDisable, unit) }
func (s Supervisor) Stop(unit string, noBlock bool) error {
	_, err := s.client().Do(supervisor.Request{Op: supervisor.OpStop, Unit: unit, NoBlock: noBlock})
	return err
}
func (s Supervisor) ResetFailed(unit string) error { return s.do(supervisor.OpResetFailed, unit) }
func (s Supervisor) Hold(unit string) error        { return s.do(supervisor.OpHold, unit) }
func (s Supervisor) Release(unit string) error     { return s.do(supervisor.OpRelease, unit) }

func (s Supervisor) Start(unit string, noBlock bool) error {
	_, err := s.client().Do(supervisor.Request{Op: supervisor.OpStart, Unit: unit, NoBlock: noBlock})
	return err
}

// Restart: a blocking stop, then Start.
func (s Supervisor) Restart(unit string, noBlock bool) error {
	if err := s.Stop(unit, false); err != nil {
		return err
	}
	return s.Start(unit, noBlock)
}

func (s Supervisor) Kill(unit string) error {
	_, err := s.client().Do(supervisor.Request{Op: supervisor.OpKill, Unit: unit, Signal: int(syscall.SIGKILL)})
	return err
}

func (s Supervisor) state(unit string) (supervisor.State, error) {
	rep, err := s.client().Do(supervisor.Request{Op: supervisor.OpState, Unit: unit})
	if err != nil {
		return supervisor.State{}, err
	}
	if rep.State == nil {
		return supervisor.State{}, errors.New("the statbus-upgrader supervisor answered no state")
	}
	return *rep.State, nil
}

func (s Supervisor) ActiveState(unit string) (string, error) {
	st, err := s.state(unit)
	return st.ActiveState, err
}

// EnabledState: a unit without a file has no enabled state, as on systemd.
func (s Supervisor) EnabledState(unit string) (string, error) {
	st, err := s.state(unit)
	switch {
	case err != nil:
		return "", err
	case st.LoadState == "not-found":
		return "", fmt.Errorf("%s: %w", unit, supervisor.ErrNotFound)
	case st.Held:
		return "held", nil
	case st.Enabled:
		return "enabled", nil
	}
	return "disabled", nil
}

func (s Supervisor) Property(unit, name string) (string, error) {
	st, err := s.state(unit)
	if err != nil {
		return "", err
	}
	switch name {
	case "LoadState":
		return st.LoadState, nil
	case "ActiveState":
		return st.ActiveState, nil
	case "Result":
		return st.Result, nil
	case "MainPID":
		return strconv.Itoa(st.MainPID), nil
	case "NRestarts":
		return strconv.Itoa(st.NRestarts), nil
	}
	return "", fmt.Errorf("property %s is not one the statbus-upgrader supervisor reports", name)
}

func (s Supervisor) Journal(unit string, lines int) (string, error) {
	rep, err := s.client().Do(supervisor.Request{Op: supervisor.OpJournal, Unit: unit, Lines: lines})
	if err != nil {
		return "", err
	}
	return strings.Join(rep.Lines, "\n"), nil
}

// KeepAfterLogout: the pod has no login sessions; its units run while the
// pod runs.
func (Supervisor) KeepAfterLogout(string) error { return nil }

func (Supervisor) JournalCommand(string) string {
	return "./sb upgrader logs (or kubectl logs deploy/statbus-upgrader)"
}
