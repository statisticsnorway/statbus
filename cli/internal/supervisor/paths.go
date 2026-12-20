package supervisor

import (
	"os"
	"os/user"
	"path/filepath"
)

// The places the supervisor and sb agree on, in the statbus-upgrader pod.

// RunDir holds the control and notify sockets: $STATBUS_UPGRADER_RUN_DIR,
// default /run/statbus-upgrader (created by the image for statbus).
// The variable exists for statbus-upgrader's main_test.go, which runs the
// supervisor as a child process outside the image, where /run is not
// writable; the chart never sets it.
func RunDir() string {
	if d := os.Getenv("STATBUS_UPGRADER_RUN_DIR"); d != "" {
		return d
	}
	return "/run/statbus-upgrader"
}

// ControlSocket is where the supervisor answers sb's operations.
func ControlSocket() string { return filepath.Join(RunDir(), "control") }

// NotifySocket is NOTIFY_SOCKET for the units.
func NotifySocket() string { return filepath.Join(RunDir(), "notify") }

// Home is the pod user's home, on the home volume.
func Home() string {
	if h := os.Getenv("HOME"); h != "" {
		return h
	}
	if u, err := user.Current(); err == nil {
		return u.HomeDir
	}
	return "/"
}

// UnitDir is where ./sb install writes the upgrader's unit file in the pod.
func UnitDir() string { return filepath.Join(Home(), ".config", "statbus-upgrader") }

// JournalPath is the supervisor's journal on the home volume.
func JournalPath() string {
	return filepath.Join(Home(), ".local", "state", "statbus-upgrader", "journal")
}
