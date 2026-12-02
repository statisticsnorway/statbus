package upgrade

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
}

// dockerRuntime is the server Runtime: Docker Compose and host files under
// the service's project directory and $HOME.
type dockerRuntime struct {
	d *Service
}

// runtime returns the Runtime the service drives. A Service with no runtime
// set (NewService and test literals) uses the server runtime.
func (d *Service) runtime() Runtime {
	if d.rt != nil {
		return d.rt
	}
	return dockerRuntime{d: d}
}
