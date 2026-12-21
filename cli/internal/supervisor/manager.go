package supervisor

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
)

// Manager is the pod's supervisor of units: it loads unit files from its
// unit directory (~/.config/statbus-upgrader, where ./sb install writes
// statbus-upgrader@.service through UpgraderManager), keeps one Service per
// loaded unit, starts the enabled units when the pod starts, and answers
// sb's UpgraderManager operations on its control socket. Its operations are
// its own, not systemctl's (doc/design/k8s-host-pod.md).
type Manager struct {
	UnitDir      string
	Spec         Specifiers // Home and User; Instance is set per unit
	Journal      *Journal
	NotifySocket string
	Env          []string

	mu       sync.Mutex
	services map[string]*Service
	waiters  map[int]chan syscall.WaitStatus // Run's commands, by pid
}

// NewManager returns a manager of the units in unitDir.
func NewManager(unitDir string, spec Specifiers, j *Journal, notifySocket string, env []string) *Manager {
	return &Manager{UnitDir: unitDir, Spec: spec, Journal: j, NotifySocket: notifySocket, Env: env, services: map[string]*Service{}, waiters: map[int]chan syscall.WaitStatus{}}
}

// ErrNotFound: no unit file for the name.
var ErrNotFound = errors.New("unit not found")

// canonical adds ".service" to a bare name.
func canonical(name string) string {
	if !strings.Contains(name, ".") {
		return name + ".service"
	}
	return name
}

// fragment is the unit file of name: <name> itself, or the template
// <prefix>@.service of an instance <prefix>@<instance>.service.
func (m *Manager) fragment(name string) (path, instance string, err error) {
	direct := filepath.Join(m.UnitDir, name)
	if _, err := os.Stat(direct); err == nil {
		return direct, "", nil
	}
	if at := strings.Index(name, "@"); at > 0 && strings.HasSuffix(name, ".service") {
		instance = strings.TrimSuffix(name[at+1:], ".service")
		tmpl := filepath.Join(m.UnitDir, name[:at+1]+".service")
		if _, err := os.Stat(tmpl); err == nil && instance != "" {
			return tmpl, instance, nil
		}
	}
	return "", "", ErrNotFound
}

func (m *Manager) parse(name string) (*Unit, string, error) {
	path, instance, err := m.fragment(name)
	if err != nil {
		return nil, "", err
	}
	text, err := os.ReadFile(path)
	if err != nil {
		return nil, path, err
	}
	files := []unitFile{{name: path, text: string(text)}}
	dropIns, err := m.dropIns(name, path)
	if err != nil {
		return nil, path, err
	}
	files = append(files, dropIns...)
	spec := m.Spec
	spec.Instance = instance
	u, err := parseUnitFiles(name, files, spec)
	if err == nil {
		for _, msg := range u.Ignored {
			m.Journal.Supervisor(name, msg)
		}
	}
	return u, path, err
}

// dropIns are the .conf files of name's drop-in directories, in file-name
// order: <unit file>.d/ (for an instance, its template's
// <prefix>@.service.d/) and <name>.d/, a file in the latter replacing the
// one of the same name in the former, as systemd reads them. The
// install-recovery harness arms a fault point with one (inject.conf).
func (m *Manager) dropIns(name, fragment string) ([]unitFile, error) {
	dirs := []string{fragment + ".d"}
	if own := filepath.Join(m.UnitDir, name) + ".d"; own != dirs[0] {
		dirs = append(dirs, own)
	}
	byName := map[string]string{}
	for _, dir := range dirs {
		entries, err := os.ReadDir(dir)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			if !e.IsDir() && strings.HasSuffix(e.Name(), ".conf") {
				byName[e.Name()] = filepath.Join(dir, e.Name())
			}
		}
	}
	names := make([]string, 0, len(byName))
	for n := range byName {
		names = append(names, n)
	}
	sort.Strings(names)
	files := make([]unitFile, 0, len(names))
	for _, n := range names {
		text, err := os.ReadFile(byName[n])
		if err != nil {
			return nil, err
		}
		files = append(files, unitFile{name: byName[n], text: string(text)})
	}
	return files, nil
}

// service returns the loaded service of name, loading it on first use.
func (m *Manager) service(name string) (*Service, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if s, ok := m.services[name]; ok {
		return s, nil
	}
	u, _, err := m.parse(name)
	if err != nil {
		return nil, err
	}
	s := NewService(u, m.Journal, m.NotifySocket, m.Env)
	m.services[name] = s
	return s, nil
}

// Reap hands a reaped status to the service whose process it was. As PID 1
// the supervisor also reaps orphans no service started; they are dropped.
func (m *Manager) Reap(pid int, ws syscall.WaitStatus) {
	m.mu.Lock()
	if ch, ok := m.waiters[pid]; ok {
		delete(m.waiters, pid)
		m.mu.Unlock()
		ch <- ws
		return
	}
	list := make([]*Service, 0, len(m.services))
	for _, s := range m.services {
		list = append(list, s)
	}
	m.mu.Unlock()
	for _, s := range list {
		if s.Reap(pid, ws) {
			return
		}
	}
}

// Notify hands a notify message to the service whose main process sent it;
// with no sender pid (not Linux) to every running service.
func (m *Manager) Notify(pid int, msg string) {
	m.mu.Lock()
	list := make([]*Service, 0, len(m.services))
	for _, s := range m.services {
		list = append(list, s)
	}
	m.mu.Unlock()
	for _, s := range list {
		p := s.Props()
		if pid == 0 || p.MainPID == pid {
			s.Notify(pid, msg)
			return
		}
	}
	if len(list) > 0 && pid != 0 {
		m.Journal.Supervisor("", fmt.Sprintf("Got notification message from PID %d, which is no unit's main process", pid))
	}
}

// enabledDir holds one empty file per enabled unit; the pod's start starts
// them, as a server's boot starts the enabled units.
func (m *Manager) enabledDir() string { return filepath.Join(m.UnitDir, "enabled") }

func (m *Manager) enabled(name string) bool {
	_, err := os.Stat(filepath.Join(m.enabledDir(), name))
	return err == nil
}

// Boot starts every enabled unit.
func (m *Manager) Boot() {
	entries, _ := os.ReadDir(m.enabledDir())
	for _, e := range entries {
		s, err := m.service(e.Name())
		if err != nil {
			m.Journal.Supervisor(e.Name(), fmt.Sprintf("Failed to load %s: %v", e.Name(), err))
			continue
		}
		_ = s.Start(true)
	}
}

// StopAll stops every running unit (the pod is being deleted).
func (m *Manager) StopAll() {
	m.mu.Lock()
	list := make([]*Service, 0, len(m.services))
	for _, s := range m.services {
		list = append(list, s)
	}
	m.mu.Unlock()
	var wg sync.WaitGroup
	for _, s := range list {
		wg.Add(1)
		go func(s *Service) { defer wg.Done(); s.Stop(false) }(s)
	}
	wg.Wait()
}

// loaded is the service of name, or an error naming the unit.
func (m *Manager) loaded(name string) (*Service, error) {
	name = canonical(name)
	s, err := m.service(name)
	if errors.Is(err, ErrNotFound) {
		return nil, fmt.Errorf("%s: %w", name, ErrNotFound)
	}
	if err != nil {
		return nil, fmt.Errorf("load %s: %w", name, err)
	}
	return s, nil
}

// Start starts the unit; without noBlock it returns when the unit is
// active (READY=1 for Type=notify) or has failed to start.
func (m *Manager) Start(name string, noBlock bool) error {
	s, err := m.loaded(name)
	if err != nil {
		return err
	}
	if err := s.Start(noBlock); err != nil {
		return fmt.Errorf("start %s: %w", canonical(name), err)
	}
	return nil
}

// Stop stops the unit (SIGTERM, then SIGKILL after TimeoutStopSec) and
// cancels a pending restart; without noBlock it returns when it is stopped.
func (m *Manager) Stop(name string, noBlock bool) error {
	s, err := m.loaded(name)
	if err != nil {
		return err
	}
	s.Stop(noBlock)
	return nil
}

// Kill sends sig to the unit's processes.
func (m *Manager) Kill(name string, sig syscall.Signal) error {
	s, err := m.loaded(name)
	if err != nil {
		return err
	}
	return s.Kill(sig)
}

// ResetFailed clears the failed state, the restart count and the start limit.
func (m *Manager) ResetFailed(name string) error {
	s, err := m.loaded(name)
	if err != nil {
		return err
	}
	s.ResetFailed()
	return nil
}

// Hold keeps the unit from starting until Release (sb install holds it
// while it repairs). A hold ends with the pod, as a runtime mask ends with
// a server's reboot.
func (m *Manager) Hold(name string, on bool) error {
	s, err := m.loaded(name)
	if err != nil {
		return err
	}
	s.SetHeld(on)
	return nil
}

// Enable makes the pod's start start the unit.
func (m *Manager) Enable(name string) error {
	name = canonical(name)
	if _, _, err := m.fragment(name); err != nil {
		return fmt.Errorf("enable %s: %w", name, err)
	}
	if err := os.MkdirAll(m.enabledDir(), 0o755); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(m.enabledDir(), name), nil, 0o644)
}

// Disable undoes Enable.
func (m *Manager) Disable(name string) error {
	err := os.Remove(filepath.Join(m.enabledDir(), canonical(name)))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

// Reload re-reads every loaded unit's file. A file that no longer loads
// keeps the unit's previous settings and fails the reload by name.
func (m *Manager) Reload() error {
	m.mu.Lock()
	names := make([]string, 0, len(m.services))
	for n := range m.services {
		names = append(names, n)
	}
	m.mu.Unlock()
	sort.Strings(names)
	var errs []error
	for _, n := range names {
		u, _, err := m.parse(n)
		if err != nil {
			errs = append(errs, fmt.Errorf("reload %s: %w", n, err))
			continue
		}
		m.mu.Lock()
		s := m.services[n]
		m.mu.Unlock()
		s.Reload(u)
	}
	return errors.Join(errs...)
}

// State is what sb reads about a unit: the same facts systemd reports for
// it on a server, named the same so the two read alike.
type State struct {
	Unit           string `json:"unit"`
	LoadState      string `json:"load_state"` // loaded, not-found
	ActiveState    string `json:"active_state"`
	SubState       string `json:"sub_state"`
	Result         string `json:"result"`
	Enabled        bool   `json:"enabled"`
	Held           bool   `json:"held"`
	MainPID        int    `json:"main_pid"`
	NRestarts      int    `json:"n_restarts"`
	ExecMainStatus int    `json:"exec_main_status"`
	UnitFile       string `json:"unit_file"`
}

// State reports the unit; a unit with no file is not-found and inactive.
func (m *Manager) State(name string) (State, error) {
	name = canonical(name)
	s, err := m.service(name)
	if errors.Is(err, ErrNotFound) {
		return State{Unit: name, LoadState: "not-found", ActiveState: StateInactive, SubState: "dead", Result: ResultSuccess}, nil
	}
	if err != nil {
		return State{}, fmt.Errorf("load %s: %w", name, err)
	}
	p := s.Props()
	path, _, _ := m.fragment(name)
	return State{
		Unit: name, LoadState: "loaded", ActiveState: p.ActiveState, SubState: p.SubState, Result: p.Result,
		Enabled: m.enabled(name), Held: s.Held(), MainPID: p.MainPID, NRestarts: p.NRestarts,
		ExecMainStatus: p.ExecMainStatus, UnitFile: path,
	}, nil
}

// JournalTail is the unit's last lines journal lines (all with lines <= 0),
// as "time identifier[pid]: message".
func (m *Manager) JournalTail(name string, lines int) ([]string, error) {
	if m.Journal == nil {
		return nil, nil
	}
	recs, err := ReadJournal(m.Journal.Path, []string{canonical(name)})
	if err != nil {
		return nil, err
	}
	if lines > 0 && len(recs) > lines {
		recs = recs[len(recs)-lines:]
	}
	out := make([]string, 0, len(recs))
	for _, r := range recs {
		out = append(out, Short(r))
	}
	return out, nil
}

// Run runs one command as the supervisor's own child (not a unit), in dir
// with the supervisor's environment plus env, its output in the journal
// under ident, and returns when it has exited: an error unless it exited 0.
// As PID 1 the supervisor reaps every child, so the command's status comes
// through Reap rather than exec.Cmd.Wait. The pod's first start runs its
// steps this way.
func (m *Manager) Run(ident, dir string, env []string, argv ...string) error {
	r, w, err := os.Pipe()
	if err != nil {
		return err
	}
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = dir
	cmd.Env = append(append([]string{}, m.Env...), env...)
	cmd.Stdout, cmd.Stderr = w, w
	done := make(chan syscall.WaitStatus, 1)
	// Hold the lock across Start so Reap cannot miss the pid.
	m.mu.Lock()
	err = cmd.Start()
	if err == nil {
		m.waiters[cmd.Process.Pid] = done
	}
	m.mu.Unlock()
	_ = w.Close()
	if err != nil {
		_ = r.Close()
		return fmt.Errorf("%s: %w", strings.Join(argv, " "), err)
	}
	pid := cmd.Process.Pid
	copied := make(chan struct{})
	go func() {
		defer close(copied)
		defer func() { _ = r.Close() }()
		sc := bufio.NewScanner(r)
		sc.Buffer(make([]byte, 64*1024), 1024*1024)
		for sc.Scan() {
			m.Journal.Unit("", ident, pid, sc.Text())
		}
	}()
	ws := <-done
	<-copied
	if code, sig := status(ws); code != 0 || sig != 0 {
		return fmt.Errorf("%s: %s", strings.Join(argv, " "), statusWord(code, sig))
	}
	return nil
}
