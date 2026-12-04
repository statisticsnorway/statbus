package supervisor

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// The unit ./sb install writes on a server loads, with the values systemd
// reads from it.
func TestParseUnitShippedFile(t *testing.T) {
	text, err := os.ReadFile(filepath.Join("..", "..", "..", "ops", "statbus-upgrader.service"))
	if err != nil {
		t.Fatal(err)
	}
	u, err := ParseUnit("statbus-upgrader@statbus.service", string(text), Specifiers{Home: "/home/statbus", User: "statbus", Instance: "statbus"})
	if err != nil {
		t.Fatal(err)
	}
	if u.Type != "notify" || u.Restart != "always" {
		t.Errorf("Type=%s Restart=%s, want notify always", u.Type, u.Restart)
	}
	if got, want := u.ExecStart, []string{"/home/statbus/statbus/sb", "upgrader", "run"}; !reflect.DeepEqual(got, want) {
		t.Errorf("ExecStart=%q, want %q", got, want)
	}
	if got, want := u.ExecStartPre, [][]string{{"/usr/bin/test", "statbus", "=", "statbus"}}; !reflect.DeepEqual(got, want) {
		t.Errorf("ExecStartPre=%q, want %q", got, want)
	}
	if u.WorkingDirectory != "/home/statbus/statbus" {
		t.Errorf("WorkingDirectory=%s", u.WorkingDirectory)
	}
	checks := []struct {
		name      string
		got, want time.Duration
	}{
		{"RestartSec", u.RestartSec, 30 * time.Second},
		{"WatchdogSec", u.WatchdogSec, 120 * time.Second},
		{"TimeoutStartSec", u.TimeoutStartSec, 120 * time.Second},
		{"TimeoutStopSec", u.TimeoutStopSec, 15 * time.Minute},
		{"StartLimitIntervalSec", u.StartLimitInterval, 600 * time.Second},
	}
	for _, c := range checks {
		if c.got != c.want {
			t.Errorf("%s=%s, want %s", c.name, c.got, c.want)
		}
	}
	if u.StartLimitBurst != 5 {
		t.Errorf("StartLimitBurst=%d", u.StartLimitBurst)
	}
	if !u.RestartForceExitStatus[42] || !u.SuccessExitStatus[42] || !u.RestartPreventExitStatus[76] || !u.RestartPreventExitStatus[78] {
		t.Errorf("exit statuses: force=%v success=%v prevent=%v", u.RestartForceExitStatus, u.SuccessExitStatus, u.RestartPreventExitStatus)
	}
	if len(u.Environment) != 1 || !strings.HasPrefix(u.Environment[0], "PATH=") {
		t.Errorf("Environment=%q", u.Environment)
	}
}

// A setting the supervisor does not implement fails the load with its name.
func TestParseUnitRefusesUnsupported(t *testing.T) {
	spec := Specifiers{Home: "/h", User: "u", Instance: "u"}
	cases := map[string]string{
		"[Service]\nExecStart=/bin/true\nKillMode=process\n":    "[Service] KillMode",
		"[Service]\nExecStart=/bin/true\nRestart=on-abnormal\n": "Restart=on-abnormal",
		"[Service]\nExecStart=-/bin/true\n":                     "prefix",
		"[Service]\nExecStart=/bin/true %n\n":                   "%n",
		"[Service]\nExecStart=/bin/true\nRestartSec=infinity\n": "RestartSec",
		"[Timer]\nOnCalendar=daily\n":                           "[Timer]",
		"[Service]\nType=notify\n":                              "no ExecStart",
	}
	for text, want := range cases {
		_, err := ParseUnit("x.service", text, spec)
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q: err=%v, want it to name %q", text, err, want)
		}
	}
}

func TestParseTimespan(t *testing.T) {
	for in, want := range map[string]time.Duration{
		"30": 30 * time.Second, "15min": 15 * time.Minute, "1min 30s": 90 * time.Second,
		"2h": 2 * time.Hour, "500ms": 500 * time.Millisecond, "0.5": 500 * time.Millisecond,
	} {
		got, err := parseTimespan(in)
		if err != nil || got != want {
			t.Errorf("parseTimespan(%q)=%s,%v want %s", in, got, err, want)
		}
	}
}
