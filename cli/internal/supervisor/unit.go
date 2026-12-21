// Package supervisor is the process supervisor of the statbus-upgrader
// image (doc/design/k8s-host-pod.md): PID 1 of the upgrader pod, standing in
// for systemd on a server host. It runs the one unit the server's user
// manager runs, statbus-upgrader@<user>.service, from the same unit file
// (ops/statbus-upgrader.service, installed by ./sb install), with the same
// restart, start-limit, notify, watchdog and stop semantics, so ./sb sees the
// same supervisor on both platforms.
//
// It implements the subset of systemd that file uses and nothing more. A key,
// value or specifier outside that subset fails the load with its name, so a
// unit file change that needs more is noticed at daemon-reload, not
// mis-run.
package supervisor

import (
	"bufio"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
)

// Unit is a loaded unit file: the settings of ops/statbus-upgrader.service
// that change what the supervisor does. Defaults are systemd's.
type Unit struct {
	Name        string // e.g. statbus-upgrader@statbus.service
	Description string

	// StartLimitInterval and StartLimitBurst: more than Burst starts within
	// Interval puts the unit in failed (start-limit-hit) until reset-failed.
	StartLimitInterval time.Duration
	StartLimitBurst    int

	// Type is "simple" (active once started) or "notify" (active at READY=1).
	Type             string
	WorkingDirectory string
	Environment      []string // KEY=VALUE, in file order
	ExecStartPre     [][]string
	ExecStart        []string

	// Restart is "no", "always" or "on-failure".
	Restart    string
	RestartSec time.Duration //nolint:staticcheck // ST1011: each field is named as its unit-file directive
	// RestartForceExitStatus restarts on these exit statuses whatever Restart
	// says; RestartPreventExitStatus never restarts on these; an exit status
	// in SuccessExitStatus counts as success, as 0 does.
	RestartForceExitStatus   map[int]bool
	RestartPreventExitStatus map[int]bool
	SuccessExitStatus        map[int]bool

	// SyslogIdentifier names the unit's own lines in the journal.
	SyslogIdentifier string

	// Named as their unit-file directives (ST1011 does not apply).
	WatchdogSec     time.Duration //nolint:staticcheck // 0: no watchdog
	TimeoutStartSec time.Duration //nolint:staticcheck // notify: READY=1 within this, else stopped and failed
	TimeoutStopSec  time.Duration //nolint:staticcheck // SIGTERM, then SIGKILL after this

	// Ignored names each key the supervisor does not know, with its file
	// and line. systemd logs an unknown key and loads the unit without it,
	// so a server's unit file gaining a directive in a later release still
	// loads here; the manager journals these at each load.
	Ignored []string
}

// Specifiers are the values of the unit specifiers the file uses: %h the
// user's home directory, %u the user name, %i the instance name.
type Specifiers struct {
	Home     string
	User     string
	Instance string
}

// systemd's defaults (systemd.service(5), systemd-system.conf(5)).
const (
	defaultRestartDelay       = 100 * time.Millisecond
	defaultTimeout            = 90 * time.Second
	defaultStartLimitInterval = 10 * time.Second
	defaultStartLimitBurst    = 5
)

// ParseUnit reads a unit file in systemd syntax for the unit name, expanding
// specifiers. It accepts the sections and keys the supervisor implements,
// and records a section or key it does not know in Unit.Ignored;
// presentation-only keys (StandardOutput=journal, SyslogIdentifier, the
// [Install] section) are read and need no action, as the supervisor's
// journal is the unit's output.
func ParseUnit(name, text string, spec Specifiers) (*Unit, error) {
	return parseUnitFiles(name, []unitFile{{name: name, text: text}}, spec)
}

// unitFile is one file of a unit: the unit file or one of its drop-ins.
type unitFile struct {
	name, text string
}

// parseUnitFiles reads the unit file and then its drop-ins in order, each
// file starting outside any section, as systemd reads them (systemd.unit(5)
// "drop-in"): a list key such as Environment= adds, a single key replaces.
func parseUnitFiles(name string, files []unitFile, spec Specifiers) (*Unit, error) {
	u := &Unit{
		Name:                     name,
		Type:                     "simple",
		Restart:                  "no",
		RestartSec:               defaultRestartDelay,
		StartLimitInterval:       defaultStartLimitInterval,
		StartLimitBurst:          defaultStartLimitBurst,
		TimeoutStartSec:          defaultTimeout,
		TimeoutStopSec:           defaultTimeout,
		RestartForceExitStatus:   map[int]bool{},
		RestartPreventExitStatus: map[int]bool{},
		SuccessExitStatus:        map[int]bool{},
	}
	for _, f := range files {
		if err := u.read(f.name, f.text, spec); err != nil {
			return nil, err
		}
	}
	if len(u.ExecStart) == 0 {
		return nil, fmt.Errorf("%s: no ExecStart", name)
	}
	return u, nil
}

// read applies one file's settings to u; name labels its errors.
func (u *Unit) read(name, text string, spec Specifiers) error {
	section := ""
	sc := bufio.NewScanner(strings.NewReader(text))
	lineNo := 0
	var pending string
	for sc.Scan() {
		lineNo++
		line := strings.TrimSpace(sc.Text())
		// A trailing backslash continues the line (systemd.syntax(7)).
		if strings.HasSuffix(line, "\\") {
			pending += strings.TrimSuffix(line, "\\") + " "
			continue
		}
		line = strings.TrimSpace(pending + line)
		pending = ""
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section = line[1 : len(line)-1]
			switch section {
			case "Unit", "Service", "Install":
			default:
				// As systemd does: the section is noted and its keys,
				// unknown to set, are ignored one by one.
				u.Ignored = append(u.Ignored, fmt.Sprintf("%s line %d: section [%s] unknown, ignoring", name, lineNo, section))
			}
			continue
		}
		key, raw, ok := strings.Cut(line, "=")
		if !ok {
			return fmt.Errorf("%s line %d: %q is not KEY=VALUE", name, lineNo, line)
		}
		key = strings.TrimSpace(key)
		value, err := expand(strings.TrimSpace(raw), spec)
		if err != nil {
			return fmt.Errorf("%s line %d (%s): %w", name, lineNo, key, err)
		}
		if err := u.set(section, key, value); errors.Is(err, errUnknownKey) {
			u.Ignored = append(u.Ignored, fmt.Sprintf("%s line %d: %v", name, lineNo, err))
		} else if err != nil {
			return fmt.Errorf("%s line %d: %w", name, lineNo, err)
		}
	}
	return sc.Err()
}

func (u *Unit) set(section, key, value string) error {
	where := "[" + section + "] " + key
	var err error
	switch section + "." + key {
	case "Unit.Description":
		u.Description = value
	case "Unit.StartLimitIntervalSec":
		u.StartLimitInterval, err = parseTimespan(value)
	case "Unit.StartLimitBurst":
		u.StartLimitBurst, err = strconv.Atoi(value)
	case "Service.Type":
		if value != "simple" && value != "notify" {
			return fmt.Errorf("%s=%s is not supported (simple or notify)", where, value)
		}
		u.Type = value
	case "Service.WorkingDirectory":
		u.WorkingDirectory = value
	case "Service.Environment":
		words, werr := splitWords(value)
		if werr != nil {
			return fmt.Errorf("%s: %w", where, werr)
		}
		for _, w := range words {
			if !strings.Contains(w, "=") {
				return fmt.Errorf("%s: %q is not KEY=VALUE", where, w)
			}
		}
		u.Environment = append(u.Environment, words...)
	case "Service.ExecStartPre", "Service.ExecStart":
		words, werr := splitWords(value)
		if werr != nil {
			return fmt.Errorf("%s: %w", where, werr)
		}
		if len(words) == 0 {
			return fmt.Errorf("%s is empty", where)
		}
		if strings.ContainsAny(words[0][:1], "-@:+!") {
			return fmt.Errorf("%s: command prefix %q is not supported", where, words[0][:1])
		}
		if !strings.HasPrefix(words[0], "/") {
			return fmt.Errorf("%s: %q is not an absolute path", where, words[0])
		}
		if key == "ExecStart" {
			if len(u.ExecStart) > 0 {
				return fmt.Errorf("%s given twice (one command for Type=%s)", where, u.Type)
			}
			u.ExecStart = words
		} else {
			u.ExecStartPre = append(u.ExecStartPre, words)
		}
	case "Service.Restart":
		switch value {
		case "no", "always", "on-failure":
			u.Restart = value
		default:
			return fmt.Errorf("%s=%s is not supported (no, always or on-failure)", where, value)
		}
	case "Service.RestartSec":
		u.RestartSec, err = parseTimespan(value)
	case "Service.RestartForceExitStatus":
		err = addStatuses(u.RestartForceExitStatus, value)
	case "Service.RestartPreventExitStatus":
		err = addStatuses(u.RestartPreventExitStatus, value)
	case "Service.SuccessExitStatus":
		err = addStatuses(u.SuccessExitStatus, value)
	case "Service.WatchdogSec":
		u.WatchdogSec, err = parseTimespan(value)
	case "Service.TimeoutStartSec":
		u.TimeoutStartSec, err = parseTimespan(value)
	case "Service.TimeoutStopSec":
		u.TimeoutStopSec, err = parseTimespan(value)
	case "Service.StandardOutput", "Service.StandardError":
		// The supervisor's journal is the unit's output.
		if value != "journal" {
			return fmt.Errorf("%s=%s is not supported (journal)", where, value)
		}
	case "Service.SyslogIdentifier":
		u.SyslogIdentifier = value
	case "Install.WantedBy":
		// Boot wiring: the supervisor starts an enabled unit at its own
		// start, as the user manager starts default.target.
		if value != "default.target" {
			return fmt.Errorf("%s=%s is not supported (default.target)", where, value)
		}
	default:
		return fmt.Errorf("%s: %w", where, errUnknownKey)
	}
	if err != nil {
		return fmt.Errorf("%s=%s: %w", where, value, err)
	}
	return nil
}

// errUnknownKey marks a key the supervisor does not know: read() records
// it in Unit.Ignored and loads the rest, as systemd does. A known key with
// a value the supervisor does not implement fails the load.
var errUnknownKey = errors.New("unknown key, ignoring")

func addStatuses(set map[int]bool, value string) error {
	for _, f := range strings.Fields(value) {
		n, err := strconv.Atoi(f)
		if err != nil || n < 0 || n > 255 {
			return fmt.Errorf("%q is not an exit status (signal names are not supported)", f)
		}
		set[n] = true
	}
	return nil
}

// expand replaces the specifiers %h, %u, %i and %%.
func expand(s string, spec Specifiers) (string, error) {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '%' {
			b.WriteByte(s[i])
			continue
		}
		if i+1 == len(s) {
			return "", fmt.Errorf("trailing %%")
		}
		i++
		switch s[i] {
		case 'h':
			b.WriteString(spec.Home)
		case 'u':
			b.WriteString(spec.User)
		case 'i':
			b.WriteString(spec.Instance)
		case '%':
			b.WriteByte('%')
		default:
			return "", fmt.Errorf("specifier %%%c is not supported", s[i])
		}
	}
	return b.String(), nil
}

// splitWords splits a command line or Environment= value into words the way
// systemd does for the forms the unit uses: whitespace separates, double
// and single quotes group, and a backslash escapes the next character.
func splitWords(s string) ([]string, error) {
	var words []string
	var cur strings.Builder
	inWord := false
	var quote byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case quote != 0:
			if c == quote {
				quote = 0
			} else if c == '\\' && i+1 < len(s) {
				i++
				cur.WriteByte(s[i])
			} else {
				cur.WriteByte(c)
			}
		case c == '"' || c == '\'':
			quote = c
			inWord = true
		case c == '\\' && i+1 < len(s):
			i++
			cur.WriteByte(s[i])
			inWord = true
		case c == ' ' || c == '\t':
			if inWord {
				words = append(words, cur.String())
				cur.Reset()
				inWord = false
			}
		default:
			cur.WriteByte(c)
			inWord = true
		}
	}
	if quote != 0 {
		return nil, fmt.Errorf("unterminated quote in %q", s)
	}
	if inWord {
		words = append(words, cur.String())
	}
	return words, nil
}

// parseTimespan reads a systemd time span (systemd.time(7)): a bare number
// is seconds; otherwise numbers with units us, ms, s, sec, m, min, h, hr, d,
// summed ("1min 30s"). "infinity" is not supported: every timeout the unit
// sets is finite.
func parseTimespan(s string) (time.Duration, error) {
	s = strings.TrimSpace(s)
	// ParseFloat also reads "inf" and "infinity"; only digits are a bare
	// number of seconds.
	if n, err := strconv.ParseFloat(s, 64); err == nil && strings.Trim(s, "0123456789.") == "" {
		if n < 0 {
			return 0, fmt.Errorf("negative time span")
		}
		return time.Duration(n * float64(time.Second)), nil
	}
	units := map[string]time.Duration{
		"us": time.Microsecond, "usec": time.Microsecond,
		"ms": time.Millisecond, "msec": time.Millisecond,
		"s": time.Second, "sec": time.Second, "second": time.Second, "seconds": time.Second,
		"m": time.Minute, "min": time.Minute, "minute": time.Minute, "minutes": time.Minute,
		"h": time.Hour, "hr": time.Hour, "hour": time.Hour, "hours": time.Hour,
		"d": 24 * time.Hour, "day": 24 * time.Hour, "days": 24 * time.Hour,
	}
	var total time.Duration
	rest := strings.ReplaceAll(s, " ", "")
	if rest == "" {
		return 0, fmt.Errorf("empty time span")
	}
	for rest != "" {
		i := 0
		for i < len(rest) && (rest[i] >= '0' && rest[i] <= '9' || rest[i] == '.') {
			i++
		}
		if i == 0 {
			return 0, fmt.Errorf("%q is not a time span", s)
		}
		n, err := strconv.ParseFloat(rest[:i], 64)
		if err != nil {
			return 0, fmt.Errorf("%q is not a time span", s)
		}
		rest = rest[i:]
		j := 0
		for j < len(rest) && rest[j] >= 'a' && rest[j] <= 'z' {
			j++
		}
		unit, ok := units[rest[:j]]
		if !ok {
			return 0, fmt.Errorf("%q: unit %q is not supported", s, rest[:j])
		}
		total += time.Duration(n * float64(unit))
		rest = rest[j:]
	}
	return total, nil
}
