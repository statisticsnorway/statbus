package k8s

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
	rc "github.com/statisticsnorway/statbus/cli/internal/upgrade/runtimecontract"
)

// rsyncContractShim records each rsync argv (one argument per line, ended
// by "=END=") and prints a --stats line.
const rsyncContractShim = `#!/bin/sh
for a in "$@"; do printf '%s\n' "$a" >>"$CONTRACT_STATE/argv"; done
echo =END= >>"$CONTRACT_STATE/argv"
echo "Number of files: 3"
`

// gitContract sets up the Kubernetes runtime over the fake API server in
// world w: the stopped services are switched off in the site repository, as
// the GitOps tool then applies them.
func gitContract(t *testing.T, w rc.World) (*GitRuntime, *fakeCluster, string) {
	t.Helper()
	g, f, person := newGitRuntime(t)
	if len(w.Stopped) > 0 {
		for _, s := range w.Stopped {
			if err := SetRunning(person, s, false); err != nil {
				t.Fatal(err)
			}
		}
		gitIn(t, person, "commit", "-q", "-am", "world")
		gitIn(t, person, "push", "-q", "origin", "master")
		f.apply(t)
	}
	f.readyAt = map[string]time.Time{}
	for _, s := range w.Unhealthy {
		f.readyAt[s] = time.Now().Add(time.Hour)
	}
	f.lastOOM = w.OOMKilled
	g.ImageExists = func(string) (bool, error) { return !w.MissingImages, nil }
	if w.MaintenanceOn {
		marker := maintenance.MarkerPath(g.ProjDir)
		if err := os.MkdirAll(filepath.Dir(marker), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(marker, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	state := t.TempDir()
	bin := t.TempDir()
	if err := os.WriteFile(filepath.Join(bin, "rsync"), []byte(rsyncContractShim), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("CONTRACT_STATE", state)
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	return g, f, state
}

// TestRuntimeContractGit runs the contract table through the Kubernetes
// runtime against the fake API server: each case reaches the meaning the
// server's runtime defines, or the difference the table names.
func TestRuntimeContractGit(t *testing.T) {
	for _, c := range rc.Cases {
		t.Run(c.Name, func(t *testing.T) {
			g, f, state := gitContract(t, c.World)
			dest, source := filepath.Join(t.TempDir(), "dest"), filepath.Join(t.TempDir(), "source")
			got := runGitContractCall(t, g, f, c.Call, dest, source)
			if want := c.WantFor(true); !reflect.DeepEqual(got, want) {
				t.Errorf("step %d %s: meaning: got %+v, want %+v", c.Step, c.Site, got, want)
			}
			placeholders := strings.NewReplacer("{pgdata}", g.PGDataDir(), "{dest}", dest, "{source}", source,
				"{uid}", fmt.Sprint(os.Getuid()), "{gid}", fmt.Sprint(os.Getgid()))
			var want [][]string
			for _, cmd := range c.GitArgv {
				var w []string
				for _, a := range cmd {
					w = append(w, placeholders.Replace(a))
				}
				want = append(want, w)
			}
			if argv := readContractArgv(t, state); !reflect.DeepEqual(argv, want) {
				t.Errorf("rsync argv:\n got %q\nwant %q", argv, want)
			}
		})
	}
}

func readContractArgv(t *testing.T, state string) [][]string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(state, "argv"))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var out [][]string
	var cur []string
	for _, l := range strings.Split(strings.TrimSuffix(string(data), "\n"), "\n") {
		if l == "=END=" {
			out, cur = append(out, cur), nil
			continue
		}
		cur = append(cur, l)
	}
	return out
}

// runGitContractCall makes the case's call and reads its outcome.
func runGitContractCall(t *testing.T, g *GitRuntime, f *fakeCluster, call rc.Call, dest, source string) rc.Outcome {
	t.Helper()
	ctx := context.Background()
	var o rc.Outcome
	stage := func(err error) string {
		if err == nil {
			return ""
		}
		if s := upgrade.FailureStage(err); s != "" {
			return s
		}
		return "error"
	}
	switch {
	case call.Apply != nil:
		a := call.Apply
		// Desired.Docker is the server's runner detail; this runtime ignores it.
		o.Stage = stage(g.Apply(ctx, upgrade.Desired{Stop: a.Stop, VerifyStoppedWithin: a.VerifyStoppedWithin, Pull: a.Pull,
			Start: a.Start, Recreate: a.Recreate, Timeout: a.Timeout, HealthyWithin: a.HealthyWithin}))
		f.mu.Lock()
		for _, s := range rc.Services {
			if f.running[s] {
				o.Running = append(o.Running, s)
			}
		}
		f.mu.Unlock()
	case call.Observe != nil:
		states, err := g.Observe(ctx, upgrade.ObserveQuery{Stopped: call.Observe.Stopped, HealthOf: call.Observe.HealthOf})
		o.Stage = stage(err)
		for _, s := range states {
			o.Observed = append(o.Observed, s.Service+" "+s.State)
			// Healthy means something only with HealthOf (ServiceState.Healthy);
			// Kubernetes also fills it from readiness on a plain listing.
			o.Healthy = o.Healthy || (call.Observe.HealthOf != "" && s.Healthy)
		}
	case call.Logs != nil:
		out, err := g.Logs(ctx, call.Logs.Service, call.Logs.Lines)
		o.Stage, o.Output = stage(err), out
	case call.Killed != "":
		st, ok := g.KilledForMemory(ctx, call.Killed)
		o.Exit = &rc.Exit{OK: ok, OOMKilled: st.OOMKilled, Running: st.Running, ExitCode: st.ExitCode}
	case call.Snapshot:
		out, err := g.SnapshotData(&bytes.Buffer{}, dest, rc.RsyncShell)
		o.Stage = stage(err)
		if strings.Contains(out, rc.SnapshotSummary) {
			o.Output = rc.SnapshotSummary
		}
	case call.Restore:
		o.Stage = stage(g.RestoreData(&bytes.Buffer{}, source))
	case call.Maintenance != nil:
		o.Stage = stage(g.SetMaintenance(call.Maintenance.On, call.Maintenance.Note))
		if b, err := os.ReadFile(maintenance.MarkerPath(g.ProjDir)); err == nil {
			o.Marker = string(b)
		}
	}
	return o
}
