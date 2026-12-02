package upgrade

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

// fakeLogsRuntime answers Logs and KilledForMemory from fixed values and
// records the calls, so the callers' handling of each outcome can be compared
// with what they did when they ran docker themselves.
type fakeLogsRuntime struct {
	Runtime
	out      string
	err      error
	state    dbContainerState
	stateOK  bool
	logCalls []string
	oomCalls []string
}

func (f *fakeLogsRuntime) Logs(_ context.Context, service string, lines int) (string, error) {
	f.logCalls = append(f.logCalls, service+":"+strconv.Itoa(lines))
	return f.out, f.err
}

func (f *fakeLogsRuntime) KilledForMemory(_ context.Context, service string) (dbContainerState, bool) {
	f.oomCalls = append(f.oomCalls, service)
	return f.state, f.stateOK
}

// TestDBLogTailThroughRuntime: dbLogTail keeps its old contract over Logs:
// output when there is any, "" only when the read failed with no output.
func TestDBLogTailThroughRuntime(t *testing.T) {
	cases := []struct {
		name string
		out  string
		err  error
		want string
	}{
		{"success", "line\n", nil, "line\n"},
		{"failed with output keeps output", "partial\n", errors.New("exit status 1"), "partial\n"},
		{"failed without output is empty", "", errors.New("exit status 1"), ""},
		{"build failure is empty", "", &logsCommandError{err: errors.New("no docker")}, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rt := &fakeLogsRuntime{out: c.out, err: c.err}
			if got := dbLogTail(context.Background(), rt, 200); got != c.want {
				t.Fatalf("dbLogTail = %q, want %q", got, c.want)
			}
			if len(rt.logCalls) != 1 || rt.logCalls[0] != "db:200" {
				t.Fatalf("Logs calls = %v, want [db:200]", rt.logCalls)
			}
		})
	}
}

// TestProbeMigrateOOMEvidenceThroughRuntime: the probe asks for the db
// service's state and a 200-line tail, and returns "" when no state is read.
func TestProbeMigrateOOMEvidenceThroughRuntime(t *testing.T) {
	start := time.Date(2026, 12, 2, 0, 0, 0, 0, time.UTC)
	rt := &fakeLogsRuntime{state: dbContainerState{OOMKilled: true}, stateOK: true}
	got := probeMigrateOOMEvidence(context.Background(), rt, "m1", start)
	want := classifyMigrateOOMEvidence(dbContainerState{OOMKilled: true}, "", "m1", start)
	if got != want || got == "" {
		t.Fatalf("probe = %q, want %q", got, want)
	}
	if strings.Join(rt.oomCalls, ",") != "db" || strings.Join(rt.logCalls, ",") != "db:200" {
		t.Fatalf("calls oom=%v logs=%v", rt.oomCalls, rt.logCalls)
	}

	none := &fakeLogsRuntime{}
	if got := probeMigrateOOMEvidence(context.Background(), none, "m1", start); got != "" {
		t.Fatalf("probe without state = %q, want empty", got)
	}
	if len(none.logCalls) != 0 {
		t.Fatalf("probe read logs without state: %v", none.logCalls)
	}
}

// TestCaptureContainerLogsThroughRuntime: each Logs outcome produces the same
// file content and progress lines as the inline docker call did.
func TestCaptureContainerLogsThroughRuntime(t *testing.T) {
	cases := []struct {
		name        string
		out         string
		err         error
		wantFile    string
		wantWarning string
	}{
		{"success", "hello\n", nil, "hello\n", ""},
		{"failed with output keeps output", "partial\n", errors.New("exit status 1"), "partial\n", ""},
		{"failed without output", "", errors.New("exit status 1"), "# capture failed: exit status 1\n", ""},
		{"build failure", "", &logsCommandError{err: errors.New("no docker")}, "# capture failed: no docker\n",
			"Warning: could not construct container log command for svc: no docker"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			projDir := t.TempDir()
			if err := os.MkdirAll(filepath.Join(projDir, "tmp", "upgrade-logs"), 0o755); err != nil {
				t.Fatal(err)
			}
			progress := NewUpgradeLog(projDir, 7, "v0.0.0-rc.test", time.Date(2026, 12, 2, 0, 0, 0, 0, time.UTC))
			rt := &fakeLogsRuntime{out: c.out, err: c.err}
			captureContainerLogs(rt, projDir, progress, []string{"svc"})
			if strings.Join(rt.logCalls, ",") != "svc:500" {
				t.Fatalf("Logs calls = %v, want [svc:500]", rt.logCalls)
			}
			base := strings.TrimSuffix(progress.RelPath(), filepath.Ext(progress.RelPath()))
			got, err := os.ReadFile(filepath.Join(projDir, "tmp", "upgrade-logs", base+".containers", "svc.log"))
			if err != nil {
				t.Fatal(err)
			}
			if string(got) != c.wantFile {
				t.Fatalf("svc.log = %q, want %q", got, c.wantFile)
			}
			logText, err := os.ReadFile(filepath.Join(projDir, "tmp", "upgrade-logs", progress.RelPath()))
			if err != nil {
				t.Fatal(err)
			}
			if c.wantWarning != "" && !strings.Contains(string(logText), c.wantWarning) {
				t.Fatalf("progress log lacks %q:\n%s", c.wantWarning, logText)
			}
		})
	}
}
