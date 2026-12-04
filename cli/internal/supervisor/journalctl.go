package supervisor

import (
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"time"
)

// Journalctl is the journalctl program: it reads the supervisor's journal
// at path with the options sb and an operator use: --user, -u UNIT
// (repeatable, shell patterns), -n N, -f, -e, -x, --no-pager, and short
// options clustered as journalctl takes them (-xeu UNIT).
func Journalctl(path string, args []string, stdout, stderr io.Writer) int {
	var (
		units  []string
		lines  = -1
		follow bool
	)
	needArg := func(i int, opt string) (string, bool) {
		if i+1 >= len(args) {
			fmt.Fprintf(stderr, "journalctl: option '%s' requires an argument\n", opt)
			return "", false
		}
		return args[i+1], true
	}
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "--user" || a == "--no-pager" || a == "--no-hostname":
		case a == "--follow":
			follow = true
		case strings.HasPrefix(a, "--unit="):
			units = append(units, strings.TrimPrefix(a, "--unit="))
		case a == "--unit":
			v, ok := needArg(i, a)
			if !ok {
				return 1
			}
			units = append(units, v)
			i++
		case strings.HasPrefix(a, "--lines="):
			n, err := strconv.Atoi(strings.TrimPrefix(a, "--lines="))
			if err != nil {
				fmt.Fprintf(stderr, "journalctl: failed to parse %s\n", a)
				return 1
			}
			lines = n
		case strings.HasPrefix(a, "-") && !strings.HasPrefix(a, "--") && len(a) > 1:
			// A cluster of short options; one that takes a value takes the
			// rest of the cluster or the next argument.
			opts := a[1:]
			for k := 0; k < len(opts); k++ {
				switch opts[k] {
				case 'x', 'q':
				case 'e':
					if lines < 0 {
						lines = 1000
					}
				case 'f':
					follow = true
				case 'u', 'n':
					v := opts[k+1:]
					if v == "" {
						var ok bool
						if v, ok = needArg(i, "-"+string(opts[k])); !ok {
							return 1
						}
						i++
					}
					if opts[k] == 'u' {
						units = append(units, v)
					} else {
						n, err := strconv.Atoi(v)
						if err != nil {
							fmt.Fprintf(stderr, "journalctl: failed to parse line count %s\n", v)
							return 1
						}
						lines = n
					}
					k = len(opts)
				default:
					fmt.Fprintf(stderr, "journalctl: option -%c is not supported by the statbus-upgrader journal\n", opts[k])
					return 1
				}
			}
		default:
			fmt.Fprintf(stderr, "journalctl: %s is not supported by the statbus-upgrader journal\n", a)
			return 1
		}
	}
	if follow && lines < 0 {
		lines = 10
	}
	recs, err := ReadJournal(path, units)
	if err != nil {
		fmt.Fprintf(stderr, "journalctl: %v\n", err)
		return 1
	}
	if len(recs) == 0 && !follow {
		fmt.Fprintln(stdout, "-- No entries --")
		return 0
	}
	if lines >= 0 && len(recs) > lines {
		recs = recs[len(recs)-lines:]
	}
	for _, r := range recs {
		fmt.Fprintln(stdout, Short(r))
	}
	if !follow {
		return 0
	}
	return followJournal(path, units, stdout)
}

// followJournal prints records appended to the journal from its current end
// on, until the process is interrupted.
func followJournal(path string, units []string, stdout io.Writer) int {
	f, err := os.Open(path)
	if err != nil {
		return 1
	}
	defer f.Close()
	off, _ := f.Seek(0, io.SeekEnd)
	var partial string
	buf := make([]byte, 64*1024)
	for {
		n, _ := f.ReadAt(buf, off)
		if n == 0 {
			// A rotation starts a new file: reopen it from the start.
			if st, err := os.Stat(path); err == nil && st.Size() < off {
				f.Close()
				if f, err = os.Open(path); err != nil {
					return 1
				}
				off = 0
				continue
			}
			time.Sleep(200 * time.Millisecond)
			continue
		}
		off += int64(n)
		chunk := partial + string(buf[:n])
		parts := strings.Split(chunk, "\n")
		partial = parts[len(parts)-1]
		for _, line := range parts[:len(parts)-1] {
			if r, ok := ParseRecord(line); ok && MatchUnit(r.Unit, units) {
				fmt.Fprintln(stdout, Short(r))
			}
		}
	}
}

// Loginctl is the loginctl program for the two calls sb makes: the user
// manager in the pod runs without a login session, as linger makes it run
// on a server, so enable-linger succeeds and Linger reads yes.
func Loginctl(args []string, stdout, stderr io.Writer) int {
	if len(args) >= 1 && args[0] == "enable-linger" {
		return 0
	}
	if len(args) >= 2 && args[0] == "show-user" {
		value := false
		for _, a := range args[2:] {
			if a == "--value" {
				value = true
			}
		}
		if value {
			fmt.Fprintln(stdout, "yes")
		} else {
			fmt.Fprintln(stdout, "Linger=yes")
		}
		return 0
	}
	fmt.Fprintf(stderr, "loginctl: %s is not supported in the statbus-upgrader pod\n", strings.Join(args, " "))
	return 1
}
