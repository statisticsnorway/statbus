package upgrade

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	rc "github.com/statisticsnorway/statbus/cli/internal/upgrade/runtimecontract"
)

// dockerContractShim is a docker that keeps the services' states as files
// under $CONTRACT_STATE (running/<svc>, unhealthy/<svc>, missing, oom) and
// records each invocation's argv, one argument per line, each command ended
// by a line "=END=".
const dockerContractShim = `#!/bin/sh
s="$CONTRACT_STATE"
for a in "$@"; do printf '%s\n' "$a" >>"$s/argv"; done
echo =END= >>"$s/argv"
ps_json() {
	for svc in db rest app worker proxy; do
		if [ -e "$s/running/$svc" ]; then st=running; elif [ "$1" = all ]; then st=exited; else continue; fi
		printf '{"ID":"%s-id","Service":"%s","State":"%s","Image":"img-%s"}\n' "$svc" "$svc" "$st" "$svc"
	done
}
case "$*" in
"compose ps --format json") ps_json ;;
"compose ps -a --format json") ps_json all ;;
"compose ps -a -q proxy"|"compose ps --all --quiet "*) echo "${@: -1}-id" ;;
"compose stop "*) shift 2; for svc in "$@"; do rm -f "$s/running/$svc"; done ;;
"compose start "*) shift 2; for svc in "$@"; do touch "$s/running/$svc"; done ;;
"compose up "*) shift 2; for svc in "$@"; do case "$svc" in -*) ;; *) touch "$s/running/$svc" ;; esac; done ;;
"start proxy-id") touch "$s/running/proxy" ;;
"compose --profile all pull"*) if [ -e "$s/missing" ]; then echo "manifest unknown" >&2; exit 1; fi ;;
"compose exec "*) if [ -e "$s/unhealthy/$3" ]; then echo "no response"; exit 2; fi ;;
"compose logs --tail "*) echo "last $4 lines" ;;
"inspect --format {{json .State}} "*)
	if [ -e "$s/oom" ]; then echo '{"Running":true,"OOMKilled":true,"ExitCode":137,"StartedAt":"2026-12-02T20:00:00Z"}'
	else echo '{"Running":true,"ExitCode":0,"StartedAt":"2026-12-02T20:00:00Z"}'; fi ;;
"run --rm "*) echo "Number of files: 3" >&2 ;;
*) echo "contract shim: unexpected docker $*" >&2; exit 97 ;;
esac
`

// dockerContract sets up the server runtime over the shim in world w.
func dockerContract(t *testing.T, w rc.World) (dockerRuntime, string) {
	t.Helper()
	root := t.TempDir()
	state := filepath.Join(root, "state")
	bin := filepath.Join(root, "bin")
	proj := filepath.Join(root, "proj")
	for _, d := range []string{filepath.Join(state, "running"), filepath.Join(state, "unhealthy"), bin, proj} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	// bash for ${@: -1}; /bin/sh is bash or dash, so name bash explicitly.
	shim := strings.Replace(dockerContractShim, "#!/bin/sh", "#!/bin/bash", 1)
	if err := os.WriteFile(filepath.Join(bin, "docker"), []byte(shim), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(proj, ".env"), []byte("COMPOSE_INSTANCE_NAME=statbus-contract\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	touch := func(p string) {
		if err := os.WriteFile(p, nil, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	stopped := map[string]bool{}
	for _, s := range w.Stopped {
		stopped[s] = true
	}
	for _, s := range rc.Services {
		if !stopped[s] {
			touch(filepath.Join(state, "running", s))
		}
	}
	for _, s := range w.Unhealthy {
		touch(filepath.Join(state, "unhealthy", s))
	}
	if w.MissingImages {
		touch(filepath.Join(state, "missing"))
	}
	if w.OOMKilled {
		touch(filepath.Join(state, "oom"))
	}
	if w.MaintenanceOn {
		if err := os.MkdirAll(filepath.Dir(maintenanceFlagHostPath(proj)), 0o755); err != nil {
			t.Fatal(err)
		}
		touch(maintenanceFlagHostPath(proj))
	}
	t.Setenv("CONTRACT_STATE", state)
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("HOME", root)
	return dockerRuntime{projDir: proj, removePath: os.Remove}, state
}

// contractDesired is the Desired a contract Apply names.
func contractDesired(a *rc.Apply) Desired {
	mode := map[string]dockerRunMode{"": dockerRunOutput, "output-file": dockerRunOutput, "log-ctx": dockerRunLogCtx, "log-capture": dockerRunLogCapture, "with-timeout": dockerRunWithTimeout, "unprepared": dockerRunUnprepared}[a.Docker.Mode]
	return Desired{
		Stop: a.Stop, VerifyStoppedWithin: a.VerifyStoppedWithin, Pull: a.Pull, Start: a.Start,
		Recreate: a.Recreate, Timeout: a.Timeout, HealthyWithin: a.HealthyWithin,
		Docker: dockerApply{Mode: mode, File: &bytes.Buffer{}, NoBuild: a.Docker.NoBuild, NoDeps: a.Docker.NoDeps,
			CommitShort: a.Docker.CommitShort, StartProxyContainer: a.Docker.StartProxyContainer},
	}
}

// readArgv reads the shim's recorded commands.
func readArgv(t *testing.T, state string) [][]string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(state, "argv"))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	var out [][]string
	var cur []string
	for _, l := range strings.Split(strings.TrimSuffix(string(data), "\n"), "\n") {
		if l == "=END=" {
			out = append(out, cur)
			cur = nil
			continue
		}
		cur = append(cur, l)
	}
	return out
}

// TestRuntimeContractDocker runs the contract table through the server
// runtime: each case reaches its meaning with exactly the docker argv the
// table pins.
func TestRuntimeContractDocker(t *testing.T) {
	for _, c := range rc.Cases {
		t.Run(c.Name, func(t *testing.T) {
			r, state := dockerContract(t, c.World)
			dest, source := filepath.Join(t.TempDir(), "dest"), filepath.Join(t.TempDir(), "source")
			got := runDockerContractCall(t, r, state, c.Call, dest, source)
			if want := c.WantFor(false); !reflect.DeepEqual(got, want) {
				t.Errorf("meaning: got %+v, want %+v", got, want)
			}
			placeholders := strings.NewReplacer("{volume}", "statbus-contract-db-data", "{dest}", dest, "{source}", source, "{rsync}", rc.RsyncShell)
			var want [][]string
			for _, cmd := range c.DockerArgv {
				var w []string
				for _, a := range cmd {
					w = append(w, placeholders.Replace(a))
				}
				want = append(want, w)
			}
			if argv := readArgv(t, state); !reflect.DeepEqual(argv, want) {
				t.Errorf("docker argv:\n got %q\nwant %q", argv, want)
			}
		})
	}
}

// runDockerContractCall makes the case's call and reads its outcome.
func runDockerContractCall(t *testing.T, r dockerRuntime, state string, call rc.Call, dest, source string) rc.Outcome {
	t.Helper()
	ctx := context.Background()
	var o rc.Outcome
	stage := func(err error) string {
		if err == nil {
			return ""
		}
		if s := FailureStage(err); s != "" {
			return s
		}
		return "error"
	}
	switch {
	case call.Apply != nil:
		o.Stage = stage(r.Apply(ctx, contractDesired(call.Apply)))
		for _, s := range rc.Services {
			if _, err := os.Stat(filepath.Join(state, "running", s)); err == nil {
				o.Running = append(o.Running, s)
			}
		}
	case call.Observe != nil:
		states, err := r.Observe(ctx, ObserveQuery{Stopped: call.Observe.Stopped, HealthOf: call.Observe.HealthOf})
		o.Stage = stage(err)
		for _, s := range states {
			o.Observed = append(o.Observed, s.Service+" "+s.State)
			// Healthy means something only with HealthOf (ServiceState.Healthy);
			// Kubernetes also fills it from readiness on a plain listing.
			o.Healthy = o.Healthy || (call.Observe.HealthOf != "" && s.Healthy)
		}
	case call.Logs != nil:
		out, err := r.Logs(ctx, call.Logs.Service, call.Logs.Lines)
		o.Stage, o.Output = stage(err), out
	case call.Killed != "":
		st, ok := r.KilledForMemory(ctx, call.Killed)
		o.Exit = &rc.Exit{OK: ok, OOMKilled: st.OOMKilled, Running: st.Running, ExitCode: st.ExitCode}
	case call.Snapshot:
		out, err := r.SnapshotData(&bytes.Buffer{}, dest, rc.RsyncShell)
		o.Stage = stage(err)
		if strings.Contains(out, rc.SnapshotSummary) {
			o.Output = rc.SnapshotSummary
		}
	case call.Restore:
		o.Stage = stage(r.RestoreData(&bytes.Buffer{}, source))
	case call.Maintenance != nil:
		o.Stage = stage(r.SetMaintenance(call.Maintenance.On, call.Maintenance.Note))
		if b, err := os.ReadFile(maintenanceFlagHostPath(r.projDir)); err == nil {
			o.Marker = string(b)
		}
	}
	return o
}
