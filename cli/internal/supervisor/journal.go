package supervisor

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Journal is the supervisor's journal: every line the unit writes and every
// state change the supervisor logs, kept in a file on the home volume (so
// it survives the pod, as the journal survives a reboot) and echoed to the
// supervisor's own output (so kubectl logs shows it). sb reads it back
// through UpgraderManager (the journal operation).
//
// One record per line: time (RFC 3339, UTC), unit name, identifier, pid and
// message, tab-separated. The file rotates once at MaxBytes; the previous
// file is kept as <file>.1.
type Journal struct {
	Path     string
	MaxBytes int64
	Echo     io.Writer // nil: no echo

	mu   sync.Mutex
	f    *os.File
	size int64
}

// Record is one journal entry.
type Record struct {
	Time       time.Time
	Unit       string
	Identifier string
	PID        int
	Message    string
}

// OpenJournal opens (creating) the journal file at p.
func OpenJournal(p string, maxBytes int64, echo io.Writer) (*Journal, error) {
	if err := os.MkdirAll(path.Dir(p), 0o755); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(p, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		return nil, err
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	return &Journal{Path: p, MaxBytes: maxBytes, Echo: echo, f: f, size: st.Size()}, nil
}

// Supervisor logs a line of the supervisor itself about unit, under the
// identifier statbus-upgrader.
func (j *Journal) Supervisor(unit, msg string) {
	j.write(Record{Time: time.Now(), Unit: unit, Identifier: "statbus-upgrader", PID: os.Getpid(), Message: msg})
}

// Unit logs a line the unit's process pid wrote.
func (j *Journal) Unit(unit string, ident string, pid int, msg string) {
	j.write(Record{Time: time.Now(), Unit: unit, Identifier: ident, PID: pid, Message: msg})
}

func (j *Journal) write(r Record) {
	if j == nil {
		return
	}
	line := strings.Join([]string{
		r.Time.UTC().Format(time.RFC3339Nano), r.Unit, r.Identifier, strconv.Itoa(r.PID),
		strings.ReplaceAll(r.Message, "\t", " "),
	}, "\t") + "\n"
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.MaxBytes > 0 && j.size+int64(len(line)) > j.MaxBytes {
		j.rotate()
	}
	if j.f != nil {
		n, _ := j.f.WriteString(line)
		j.size += int64(n)
	}
	if j.Echo != nil {
		_, _ = fmt.Fprintln(j.Echo, Short(r))
	}
}

func (j *Journal) rotate() {
	_ = j.f.Close()
	_ = os.Rename(j.Path, j.Path+".1")
	f, err := os.OpenFile(j.Path, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o644)
	if err != nil {
		j.f = nil
		return
	}
	j.f, j.size = f, 0
}

// Close closes the file.
func (j *Journal) Close() error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.f == nil {
		return nil
	}
	return j.f.Close()
}

// Short renders r as journalctl's default output does:
// "Dec 04 17:00:00 host identifier[pid]: message", local time.
func Short(r Record) string {
	host, _ := os.Hostname()
	return fmt.Sprintf("%s %s %s[%d]: %s", r.Time.Local().Format("Jan 02 15:04:05"), host, r.Identifier, r.PID, r.Message)
}

// ReadJournal returns the records of the journal at p (the rotated file
// first) whose unit matches one of units (shell patterns, as journalctl -u
// takes them); no units means all.
func ReadJournal(p string, units []string) ([]Record, error) {
	var out []Record
	for _, f := range []string{p + ".1", p} {
		recs, err := readFile(f, units)
		if err != nil {
			return nil, err
		}
		out = append(out, recs...)
	}
	return out, nil
}

func readFile(p string, units []string) ([]Record, error) {
	f, err := os.Open(p)
	if os.IsNotExist(err) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer func() { _ = f.Close() }()
	var out []Record
	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 64*1024), 2*1024*1024)
	for sc.Scan() {
		r, ok := ParseRecord(sc.Text())
		if ok && MatchUnit(r.Unit, units) {
			out = append(out, r)
		}
	}
	return out, sc.Err()
}

// ParseRecord reads one journal line.
func ParseRecord(line string) (Record, bool) {
	parts := strings.SplitN(line, "\t", 5)
	if len(parts) != 5 {
		return Record{}, false
	}
	t, err := time.Parse(time.RFC3339Nano, parts[0])
	if err != nil {
		return Record{}, false
	}
	pid, _ := strconv.Atoi(parts[3])
	return Record{Time: t, Unit: parts[1], Identifier: parts[2], PID: pid, Message: parts[4]}, true
}

// MatchUnit reports whether unit matches one of patterns. A pattern without
// a suffix matches with ".service" added, as journalctl -u does; a bare
// template name (statbus-upgrader) matches no instance, as on systemd.
func MatchUnit(unit string, patterns []string) bool {
	if len(patterns) == 0 {
		return true
	}
	for _, p := range patterns {
		for _, q := range []string{p, p + ".service"} {
			if ok, _ := path.Match(q, unit); ok {
				return true
			}
		}
	}
	return false
}
