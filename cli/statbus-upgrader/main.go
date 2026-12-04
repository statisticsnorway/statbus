// statbus-upgrader is the process supervisor of the statbus-upgrader image
// (doc/design/k8s-host-pod.md): PID 1 of the upgrader pod, standing where a
// server host's systemd user manager stands. It is not systemd and does not
// answer as systemd's commands; sb reaches it through UpgraderManager on its
// control socket, and an operator through ./sb upgrader status|start|stop.
//
// As the supervisor it:
//   - loads units from $HOME/.config/statbus-upgrader (./sb install writes
//     statbus-upgrader@.service there) and starts the enabled ones;
//   - answers operations on $STATBUS_UPGRADER_RUN_DIR/control;
//   - gives units NOTIFY_SOCKET=$STATBUS_UPGRADER_RUN_DIR/notify (the
//     sd_notify protocol, which the upgrader speaks on a server too);
//   - writes the journal to $HOME/.local/state/statbus-upgrader/journal and
//     echoes it to its output (kubectl logs);
//   - reaps every process, as PID 1;
//   - stops the units and exits on SIGTERM (pod deletion).
package main

import (
	"fmt"
	"os"
	"os/signal"
	"os/user"
	"strings"
	"syscall"

	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

const journalMaxBytes = 64 << 20

func main() {
	if len(os.Args) > 1 {
		fmt.Fprintf(os.Stderr, "statbus-upgrader takes no arguments (got %s); manage the upgrader with ./sb upgrader\n", strings.Join(os.Args[1:], " "))
		os.Exit(2)
	}
	if err := supervise(); err != nil {
		fmt.Fprintf(os.Stderr, "statbus-upgrader: %v\n", err)
		os.Exit(1)
	}
}

func supervise() error {
	u, err := user.Current()
	if err != nil {
		return fmt.Errorf("who am I: %w", err)
	}
	if err := os.MkdirAll(supervisor.RunDir(), 0o700); err != nil {
		return err
	}
	j, err := supervisor.OpenJournal(supervisor.JournalPath(), journalMaxBytes, os.Stdout)
	if err != nil {
		return fmt.Errorf("open the journal: %w", err)
	}
	defer func() { _ = j.Close() }()

	unitDir := supervisor.UnitDir()
	notify := supervisor.NotifySocket()
	// The units start from the pod's environment (the chart's settings for
	// the upgrader), as the user manager's environment carries the login's.
	m := supervisor.NewManager(unitDir, supervisor.Specifiers{Home: supervisor.Home(), User: u.Username}, j, notify, os.Environ())

	stopReap := make(chan struct{})
	go supervisor.Reap(stopReap, m.Reap)
	nconn, err := supervisor.ListenNotify(notify, m.Notify)
	if err != nil {
		return fmt.Errorf("notify socket: %w", err)
	}
	defer func() { _ = nconn.Close() }()
	ctl, err := supervisor.ServeControl(supervisor.ControlSocket(), m)
	if err != nil {
		return fmt.Errorf("control socket: %w", err)
	}
	defer func() { _ = ctl.Close() }()

	term := make(chan os.Signal, 1)
	signal.Notify(term, syscall.SIGTERM, syscall.SIGINT)
	j.Supervisor("", fmt.Sprintf("statbus-upgrader supervisor started as %s (PID %d), units from %s", u.Username, os.Getpid(), unitDir))
	// The first start (firststart.go) runs before the enabled units start,
	// with the control socket up: its ./sb install installs and starts the
	// upgrader through it. A failure ends the supervisor with an error, so
	// the pod restarts and the first start resumes.
	started := make(chan error, 1)
	go func() { started <- runFirstStart(m, j) }()
	var s os.Signal
	select {
	case s = <-term:
	case err := <-started:
		if err != nil {
			j.Supervisor("", fmt.Sprintf("First start failed: %v", err))
			m.StopAll()
			close(stopReap)
			return fmt.Errorf("first start: %w", err)
		}
		m.Boot()
		s = <-term
	}
	j.Supervisor("", fmt.Sprintf("Received %v; stopping all units.", s))
	m.StopAll()
	close(stopReap)
	j.Supervisor("", "All units stopped; exiting.")
	return nil
}
