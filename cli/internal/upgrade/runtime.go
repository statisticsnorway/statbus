package upgrade

import "context"

// Runtime is the one interface through which sb upgrade service drives the
// platform it runs on: a server (Docker Compose, systemd) or Kubernetes.
// The approved cut (doc/design/one-upgrader-inventory.md, owner 2026-12-02)
// is Apply, Observe, Logs, KilledForMemory, Handover, SetMaintenance and
// DataPaths. Step 2 of ticket c1b7dx routes the server calls through it one
// group per commit, so the interface grows with each group; methods not yet
// routed are not declared yet.
type Runtime interface {
	// SetMaintenance turns the maintenance page on (with the note shown to
	// visitors) or off. Removing an absent flag is success.
	SetMaintenance(on bool, note string) error

	// Logs returns the last lines of a service's output. On a failed read it
	// returns whatever output was captured together with the error; a
	// *logsCommandError marks a command that could not be constructed.
	Logs(ctx context.Context, service string, lines int) (string, error)

	// KilledForMemory reports how a service's container last ended, the
	// evidence the migration OOM classifier reads (OOMKilled, exit code,
	// start time). ok=false means no evidence could be read. It carries the
	// evidence rather than a bare bool because the classifier distinguishes
	// an OS memory kill from a plain SIGKILL exit and a restart during the
	// migration (migrate_oom_probe.go).
	KilledForMemory(ctx context.Context, service string) (st dbContainerState, ok bool)
}

// dockerRuntime is the server Runtime: Docker Compose and host files under
// the service's project directory and $HOME.
type dockerRuntime struct {
	projDir    string
	removePath func(path string) error
}

// logsCommandError is a Logs failure to construct the command at all, as
// distinct from a command that ran and failed. Its text is the underlying
// error's, unchanged.
type logsCommandError struct{ err error }

func (e *logsCommandError) Error() string { return e.err.Error() }
func (e *logsCommandError) Unwrap() error { return e.err }

// runtime returns the Runtime the service drives. A Service with no runtime
// set (NewService and test literals) uses the server runtime.
func (d *Service) runtime() Runtime {
	if d.rt != nil {
		return d.rt
	}
	return dockerRuntime{projDir: d.projDir, removePath: d.removePath}
}
