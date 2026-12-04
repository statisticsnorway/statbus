// statbus-upgrader is the process supervisor of the statbus-upgrader image
// (doc/design/k8s-host-pod.md): PID 1 of the upgrader pod, standing in for a
// server host's systemd user manager. The image links systemctl, journalctl
// and loginctl to this program; called by one of those names it is that
// command, so ./sb and an operator use the pod as they use a server.
//
// As the supervisor it:
//   - loads units from $HOME/.config/systemd/user (./sb install writes
//     statbus-upgrader@.service there, as on a server);
//   - starts the enabled ones (default.target.wants);
//   - answers systemctl on $STATBUS_UPGRADER_RUN_DIR/control;
//   - gives units NOTIFY_SOCKET=$STATBUS_UPGRADER_RUN_DIR/notify;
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
	"path/filepath"
	"strings"
	"syscall"

	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

const journalMaxBytes = 64 << 20

func runDir() string {
	if d := os.Getenv("STATBUS_UPGRADER_RUN_DIR"); d != "" {
		return d
	}
	return "/run/statbus-upgrader"
}

func home() string {
	if h := os.Getenv("HOME"); h != "" {
		return h
	}
	if u, err := user.Current(); err == nil {
		return u.HomeDir
	}
	return "/"
}

func journalPath() string {
	return filepath.Join(home(), ".local", "state", "statbus-upgrader", "journal")
}

func main() {
	args := os.Args[1:]
	switch filepath.Base(os.Args[0]) {
	case "systemctl":
		os.Exit(supervisor.SystemctlClient(filepath.Join(runDir(), "control"), args, os.Stdout, os.Stderr))
	case "journalctl":
		os.Exit(supervisor.Journalctl(journalPath(), args, os.Stdout, os.Stderr))
	case "loginctl":
		os.Exit(supervisor.Loginctl(args, os.Stdout, os.Stderr))
	}
	if len(args) > 0 {
		fmt.Fprintf(os.Stderr, "statbus-upgrader takes no arguments (got %s); as systemctl, journalctl or loginctl it is that command\n", strings.Join(args, " "))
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
	if err := os.MkdirAll(runDir(), 0o700); err != nil {
		return err
	}
	j, err := supervisor.OpenJournal(journalPath(), journalMaxBytes, os.Stdout)
	if err != nil {
		return fmt.Errorf("open the journal: %w", err)
	}
	defer j.Close()

	unitDir := filepath.Join(home(), ".config", "systemd", "user")
	notify := filepath.Join(runDir(), "notify")
	// The units start from the pod's environment (the chart's settings for
	// the upgrader), as the user manager's environment carries the login's.
	m := supervisor.NewManager(unitDir, supervisor.Specifiers{Home: home(), User: u.Username}, j, notify, os.Environ())

	stopReap := make(chan struct{})
	go supervisor.Reap(stopReap, m.Reap)
	nconn, err := supervisor.ListenNotify(notify, m.Notify)
	if err != nil {
		return fmt.Errorf("notify socket: %w", err)
	}
	defer nconn.Close()
	ctl, err := supervisor.ServeControl(filepath.Join(runDir(), "control"), m)
	if err != nil {
		return fmt.Errorf("control socket: %w", err)
	}
	defer ctl.Close()

	term := make(chan os.Signal, 1)
	signal.Notify(term, syscall.SIGTERM, syscall.SIGINT)
	j.Supervisor("", fmt.Sprintf("statbus-upgrader supervisor started as %s (PID %d), units from %s", u.Username, os.Getpid(), unitDir))
	m.Boot()
	s := <-term
	j.Supervisor("", fmt.Sprintf("Received %v; stopping all units.", s))
	m.StopAll()
	close(stopReap)
	j.Supervisor("", "All units stopped; exiting.")
	return nil
}
