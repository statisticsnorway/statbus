package supervisor

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"syscall"
)

// Manager is the user service manager of the pod: it loads units from the
// user's unit directory (~/.config/systemd/user, where ./sb install writes
// statbus-upgrader@.service), keeps one Service per loaded unit, starts the
// enabled units at boot (default.target.wants), and answers the systemctl
// verbs sb uses, with systemctl's output and exit statuses.
type Manager struct {
	UnitDir      string
	Spec         Specifiers // Home and User; Instance is set per unit
	Journal      *Journal
	NotifySocket string
	Env          []string

	mu       sync.Mutex
	services map[string]*Service
}

// NewManager returns a manager of the units in unitDir.
func NewManager(unitDir string, spec Specifiers, j *Journal, notifySocket string, env []string) *Manager {
	return &Manager{UnitDir: unitDir, Spec: spec, Journal: j, NotifySocket: notifySocket, Env: env, services: map[string]*Service{}}
}

// errNotFound: no unit file for the name.
var errNotFound = errors.New("not found")

// canonical adds ".service" to a bare name, as systemctl does.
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
	return "", "", errNotFound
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
	spec := m.Spec
	spec.Instance = instance
	u, err := ParseUnit(name, string(text), spec)
	return u, path, err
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

// wantsDir is where enable links units (the user manager's default.target).
func (m *Manager) wantsDir() string { return filepath.Join(m.UnitDir, "default.target.wants") }

func (m *Manager) enabled(name string) bool {
	_, err := os.Lstat(filepath.Join(m.wantsDir(), name))
	return err == nil
}

// Boot starts every enabled unit, as the user manager reaches
// default.target at login or with linger.
func (m *Manager) Boot() {
	entries, _ := os.ReadDir(m.wantsDir())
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

// Systemctl runs one systemctl command line (without the program name) and
// returns what systemctl would print and its exit status. It accepts the
// verbs and options sb and an operator use with the upgrader unit; anything
// else is refused by name.
func (m *Manager) Systemctl(args []string, stdout, stderr io.Writer) int {
	var (
		user, noBlock, quiet, now, runtime, value bool
		props                                     []string
		signal                                    = syscall.SIGTERM
		words                                     []string
	)
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "--user":
			user = true
		case a == "--no-block":
			noBlock = true
		case a == "--quiet" || a == "-q":
			quiet = true
		case a == "--no-pager" || a == "--full" || a == "-l":
		case a == "--now":
			now = true
		case a == "--runtime":
			runtime = true
		case a == "--value":
			value = true
		case a == "-p" || a == "--property":
			if i+1 == len(args) {
				fmt.Fprintf(stderr, "option '%s' requires an argument\n", a)
				return 1
			}
			i++
			props = append(props, strings.Split(args[i], ",")...)
		case strings.HasPrefix(a, "--property="):
			props = append(props, strings.Split(strings.TrimPrefix(a, "--property="), ",")...)
		case strings.HasPrefix(a, "--signal=") || a == "-s":
			name := strings.TrimPrefix(a, "--signal=")
			if a == "-s" {
				if i+1 == len(args) {
					fmt.Fprintln(stderr, "option '-s' requires an argument")
					return 1
				}
				i++
				name = args[i]
			}
			sig, ok := signalByName(name)
			if !ok {
				fmt.Fprintf(stderr, "Failed to parse signal string %s.\n", name)
				return 1
			}
			signal = sig
		case strings.HasPrefix(a, "-"):
			fmt.Fprintf(stderr, "systemctl: option %s is not supported by the statbus-upgrader supervisor\n", a)
			return 1
		default:
			words = append(words, a)
		}
	}
	if !user {
		// Only the user manager runs here, as only `systemctl --user` reaches
		// the upgrader unit on a server.
		fmt.Fprintln(stderr, "System has not been booted with systemd as init system (PID 1). Can't operate.")
		fmt.Fprintln(stderr, "Failed to connect to bus: Host is down")
		return 1
	}
	if len(words) == 0 {
		fmt.Fprintln(stderr, "systemctl: a verb is required")
		return 1
	}
	verb, names := words[0], words[1:]
	for i := range names {
		names[i] = canonical(names[i])
	}
	if verb == "daemon-reload" {
		return m.daemonReload(stderr)
	}
	if len(names) == 0 {
		fmt.Fprintf(stderr, "Too few arguments.\n")
		return 1
	}
	_ = runtime
	exit := 0
	for _, name := range names {
		if code := m.one(verb, name, now, noBlock, quiet, value, props, signal, stdout, stderr); code != 0 && exit == 0 {
			exit = code
		}
	}
	return exit
}

func (m *Manager) one(verb, name string, now, noBlock, quiet, value bool, props []string, signal syscall.Signal, stdout, stderr io.Writer) int {
	s, err := m.service(name)
	notFound := errors.Is(err, errNotFound)
	if err != nil && !notFound {
		fmt.Fprintf(stderr, "Failed to load %s: %v\n", name, err)
		return 1
	}
	switch verb {
	case "start", "restart":
		if notFound {
			fmt.Fprintf(stderr, "Failed to %s %s: Unit %s not found.\n", verb, name, name)
			return 5
		}
		if verb == "restart" {
			s.Stop(false)
		}
		return m.reportStart(name, s.Start(noBlock), stderr)
	case "stop":
		if notFound {
			fmt.Fprintf(stderr, "Failed to stop %s: Unit %s not loaded.\n", name, name)
			return 5
		}
		s.Stop(noBlock)
		return 0
	case "kill":
		if notFound {
			fmt.Fprintf(stderr, "Failed to kill unit %s: Unit %s not loaded.\n", name, name)
			return 1
		}
		if err := s.Kill(signal); err != nil {
			fmt.Fprintf(stderr, "Failed to kill unit %s: %v\n", name, err)
			return 1
		}
		return 0
	case "reset-failed":
		if notFound {
			fmt.Fprintf(stderr, "Failed to reset failed state of unit %s: Unit %s not loaded.\n", name, name)
			return 1
		}
		s.ResetFailed()
		return 0
	case "mask", "unmask":
		if notFound {
			fmt.Fprintf(stderr, "Failed to %s unit: Unit file %s does not exist.\n", verb, name)
			return 1
		}
		s.SetMasked(verb == "mask")
		return 0
	case "enable":
		if notFound {
			fmt.Fprintf(stderr, "Failed to enable unit: Unit file %s does not exist.\n", name)
			return 1
		}
		if err := m.enable(name, stderr); err != nil {
			fmt.Fprintf(stderr, "Failed to enable unit: %v\n", err)
			return 1
		}
		if now {
			return m.reportStart(name, s.Start(noBlock), stderr)
		}
		return 0
	case "disable":
		if notFound {
			fmt.Fprintf(stderr, "Failed to disable unit: Unit file %s does not exist.\n", name)
			return 1
		}
		link := filepath.Join(m.wantsDir(), name)
		if _, err := os.Lstat(link); err == nil {
			if err := os.Remove(link); err != nil {
				fmt.Fprintf(stderr, "Failed to disable unit: %v\n", err)
				return 1
			}
			fmt.Fprintf(stderr, "Removed \"%s\".\n", link)
		}
		if now {
			s.Stop(noBlock)
		}
		return 0
	case "is-active":
		state := StateInactive
		if !notFound {
			state = s.Props().ActiveState
		}
		if !quiet {
			fmt.Fprintln(stdout, state)
		}
		if state == StateActive {
			return 0
		}
		return 3
	case "is-failed":
		state := StateInactive
		if !notFound {
			state = s.Props().ActiveState
		}
		if !quiet {
			fmt.Fprintln(stdout, state)
		}
		if state == StateFailed {
			return 0
		}
		return 1
	case "is-enabled":
		if notFound {
			if !quiet {
				fmt.Fprintf(stderr, "Failed to get unit file state for %s: No such file or directory\n", name)
			}
			return 1
		}
		state := m.unitFileState(name, s)
		if !quiet {
			fmt.Fprintln(stdout, state)
		}
		if state == "enabled" {
			return 0
		}
		return 1
	case "show":
		m.show(name, s, notFound, props, value, stdout)
		return 0
	case "status":
		if notFound {
			fmt.Fprintf(stderr, "Unit %s could not be found.\n", name)
			return 4
		}
		m.status(name, s, stdout)
		if s.Props().ActiveState == StateActive {
			return 0
		}
		return 3
	}
	fmt.Fprintf(stderr, "systemctl: verb %s is not supported by the statbus-upgrader supervisor\n", verb)
	return 1
}

func (m *Manager) reportStart(name string, err error, stderr io.Writer) int {
	switch {
	case err == nil:
		return 0
	case errors.Is(err, ErrMasked):
		fmt.Fprintf(stderr, "Failed to start %s: Unit %s is masked.\n", name, name)
	case errors.Is(err, ErrStartLimit):
		fmt.Fprintf(stderr, "Job for %s failed because start of the service was attempted too often.\n", name)
		fmt.Fprintf(stderr, "See \"systemctl --user status %s\" and \"journalctl --user -xeu %s\" for details.\n", name, name)
	default:
		fmt.Fprintf(stderr, "Job for %s failed because %v.\n", name, err)
		fmt.Fprintf(stderr, "See \"systemctl --user status %s\" and \"journalctl --user -xeu %s\" for details.\n", name, name)
	}
	return 1
}

func (m *Manager) enable(name string, stderr io.Writer) error {
	path, _, err := m.fragment(name)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(m.wantsDir(), 0o755); err != nil {
		return err
	}
	link := filepath.Join(m.wantsDir(), name)
	if m.enabled(name) {
		return nil
	}
	target := filepath.Join("..", filepath.Base(path))
	if err := os.Symlink(target, link); err != nil {
		return err
	}
	fmt.Fprintf(stderr, "Created symlink %s → %s.\n", link, path)
	return nil
}

func (m *Manager) unitFileState(name string, s *Service) string {
	if s.Masked() {
		return "masked-runtime"
	}
	if m.enabled(name) {
		return "enabled"
	}
	return "disabled"
}

// daemonReload re-reads every loaded unit's file. A file that no longer
// loads keeps the unit's previous settings and fails the reload by name.
func (m *Manager) daemonReload(stderr io.Writer) int {
	m.mu.Lock()
	names := make([]string, 0, len(m.services))
	for n := range m.services {
		names = append(names, n)
	}
	m.mu.Unlock()
	sort.Strings(names)
	exit := 0
	for _, n := range names {
		u, _, err := m.parse(n)
		if err != nil {
			fmt.Fprintf(stderr, "Failed to reload %s: %v\n", n, err)
			exit = 1
			continue
		}
		m.mu.Lock()
		s := m.services[n]
		m.mu.Unlock()
		s.Reload(u)
	}
	return exit
}

// properties are the properties show prints without -p, in this order.
var properties = []string{"Id", "Description", "LoadState", "ActiveState", "SubState", "Result", "UnitFileState", "MainPID", "NRestarts", "ExecMainStatus", "FragmentPath"}

func (m *Manager) show(name string, s *Service, notFound bool, props []string, value bool, stdout io.Writer) {
	if len(props) == 0 {
		props = properties
	}
	get := func(p string) string {
		if notFound {
			switch p {
			case "Id":
				return name
			case "LoadState":
				return "not-found"
			case "ActiveState":
				return StateInactive
			case "SubState":
				return "dead"
			case "MainPID", "NRestarts", "ExecMainStatus":
				return "0"
			case "Result":
				return ResultSuccess
			}
			return ""
		}
		st := s.Props()
		u := s.Unit()
		switch p {
		case "Id":
			return name
		case "Description":
			return u.Description
		case "LoadState":
			if s.Masked() {
				return "masked"
			}
			return "loaded"
		case "ActiveState":
			return st.ActiveState
		case "SubState":
			return st.SubState
		case "Result":
			return st.Result
		case "UnitFileState":
			return m.unitFileState(name, s)
		case "MainPID":
			return fmt.Sprint(st.MainPID)
		case "NRestarts":
			return fmt.Sprint(st.NRestarts)
		case "ExecMainStatus":
			return fmt.Sprint(st.ExecMainStatus)
		case "FragmentPath":
			path, _, _ := m.fragment(name)
			return path
		}
		return ""
	}
	for _, p := range props {
		if value {
			fmt.Fprintln(stdout, get(p))
		} else {
			fmt.Fprintf(stdout, "%s=%s\n", p, get(p))
		}
	}
}

func (m *Manager) status(name string, s *Service, stdout io.Writer) {
	st := s.Props()
	u := s.Unit()
	path, _, _ := m.fragment(name)
	fmt.Fprintf(stdout, "● %s - %s\n", name, u.Description)
	fmt.Fprintf(stdout, "     Loaded: loaded (%s; %s)\n", path, m.unitFileState(name, s))
	fmt.Fprintf(stdout, "     Active: %s (%s)\n", st.ActiveState, st.SubState)
	if st.MainPID != 0 {
		fmt.Fprintf(stdout, "   Main PID: %d\n", st.MainPID)
	}
	if st.NRestarts > 0 {
		fmt.Fprintf(stdout, "   Restarts: %d\n", st.NRestarts)
	}
	if m.Journal == nil {
		return
	}
	recs, err := ReadJournal(m.Journal.Path, []string{name})
	if err != nil || len(recs) == 0 {
		return
	}
	if len(recs) > 10 {
		recs = recs[len(recs)-10:]
	}
	fmt.Fprintln(stdout)
	for _, r := range recs {
		fmt.Fprintln(stdout, Short(r))
	}
}

func signalByName(name string) (syscall.Signal, bool) {
	n := strings.TrimPrefix(strings.ToUpper(name), "SIG")
	sigs := map[string]syscall.Signal{
		"TERM": syscall.SIGTERM, "KILL": syscall.SIGKILL, "INT": syscall.SIGINT, "HUP": syscall.SIGHUP,
		"QUIT": syscall.SIGQUIT, "ABRT": syscall.SIGABRT, "USR1": syscall.SIGUSR1, "USR2": syscall.SIGUSR2,
		"CONT": syscall.SIGCONT, "STOP": syscall.SIGSTOP,
	}
	s, ok := sigs[n]
	return s, ok
}
