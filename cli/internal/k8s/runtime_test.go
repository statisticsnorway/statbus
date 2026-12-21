package k8s

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
	"github.com/statisticsnorway/statbus/cli/internal/testgit"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// fakeCluster is a Kubernetes API that applies the site repository the way
// a GitOps tool does: each watch request reads the pushed values-site.yaml
// and moves the workloads (and their pods) to its running switches at its
// commitShort. Pods carry the chart's component label.
type fakeCluster struct {
	mu       sync.Mutex
	bare     string
	ns       string
	watches  int
	lastOOM  bool
	versions map[string]string // service -> version its pod runs
	settings map[string]string // service -> settings version its pods carry
	running  map[string]bool
	// unrouted services' pods are Ready but not yet ready endpoints of
	// their Service (kube-proxy has not caught up).
	unrouted map[string]bool
	// refusing services have a ready endpoint that kube-proxy does not
	// route yet: their Service refuses connections.
	refusing map[string]bool
	// lag watches pass before the cluster applies the pushed values (a sync
	// that holds the next commit).
	lag int
	// readyAt holds a running service's pod not ready until then (a slow
	// first boot).
	readyAt map[string]time.Time
	// secrets are the Secrets written (PUT), by name: data and
	// resourceVersion, which changes only when the data does.
	secrets map[string]fakeSecret
	rv      int
	// ageKeyFile is the age private key of the site repository's
	// recipient: the operator's, never given to the upgrader.
	ageKeyFile string
}

type fakeSecret struct {
	Data            map[string]string
	ResourceVersion string
}

// env is the environment Secret statbus-env-<svc> holds.
func (f *fakeCluster) env(t *testing.T, svc string) map[string]string {
	t.Helper()
	f.mu.Lock()
	defer f.mu.Unlock()
	out := map[string]string{}
	for k, v := range f.secrets["statbus-env-"+svc].Data {
		b, err := base64.StdEncoding.DecodeString(v)
		if err != nil {
			t.Fatal(err)
		}
		out[k] = string(b)
	}
	return out
}

// ready reports whether the service's running pod is ready now.
func (f *fakeCluster) ready(svc string) bool {
	return !time.Now().Before(f.readyAt[svc])
}

func (f *fakeCluster) apply(t *testing.T) {
	cmd := exec.Command("git", testgit.Args("--git-dir", f.bare, "show", "master:"+ValuesFile)...)
	cmd.Env = testgit.Env()
	out, err := cmd.Output()
	if err != nil {
		t.Errorf("read pushed values: %v", err)
		return
	}
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, ValuesFile), out, 0o644); err != nil {
		t.Fatal(err)
	}
	version, _ := CommitShort(dir)
	// As the chart renders each workload's template, running or not: the
	// service's own <svc>CommitShort, else the site's commitShort.
	serviceVersion := func(svc string) string {
		for _, l := range strings.Split(string(out), "\n") {
			if v, ok := strings.CutPrefix(l, svc+"CommitShort:"); ok {
				return strings.Trim(strings.TrimSpace(v), `"'`)
			}
		}
		return version
	}
	in := false
	for _, l := range strings.Split(string(out), "\n") {
		if l == "running:" {
			in = true
			continue
		}
		if in && strings.HasPrefix(l, "  ") {
			k, v, _ := strings.Cut(strings.TrimSpace(l), ":")
			f.running[k] = strings.TrimSpace(v) == "true"
			f.versions[k] = serviceVersion(k)
			f.settings[k], _ = ServiceSettings(dir, k)
		}
	}
}

func (f *fakeCluster) server(t *testing.T) *httptest.Server {
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.mu.Lock()
		defer f.mu.Unlock()
		p := r.URL.Path
		switch {
		case r.URL.Query().Get("watch") == "1":
			f.watches++
			if f.lag > 0 {
				f.lag--
			} else {
				f.apply(t)
			}
			_, _ = fmt.Fprintln(w, `{"type":"MODIFIED"}`)
		case strings.HasPrefix(p, "/apis/apps/v1/namespaces/"+f.ns+"/"):
			svc := p[strings.LastIndex(p, "/")+1:]
			want := int32(0)
			if f.running[svc] {
				want = 1
			}
			ready := want
			if !f.ready(svc) {
				ready = 0
			}
			o := map[string]any{
				"metadata": map[string]any{"generation": 1, "resourceVersion": "7"},
				"spec": map[string]any{"replicas": want, "template": map[string]any{
					"metadata": map[string]any{"annotations": map[string]any{"statbus/settings": f.settings[svc]}},
					"spec": map[string]any{
						"containers": []any{map[string]any{"image": "ghcr.io/x/" + svc + ":" + f.versions[svc]}}}}},
				"status": map[string]any{"observedGeneration": 1, "replicas": want, "updatedReplicas": want, "readyReplicas": ready},
			}
			_ = json.NewEncoder(w).Encode(o)
		case p == "/api/v1/namespaces/"+f.ns+"/pods/db-0":
			if f.running["db"] {
				_, _ = fmt.Fprintln(w, `{}`)
			} else {
				http.Error(w, `{}`, http.StatusNotFound)
			}
		case p == "/api/v1/namespaces/"+f.ns+"/pods":
			svc := strings.TrimPrefix(r.URL.Query().Get("labelSelector"), "app.kubernetes.io/component=")
			var items []any
			if f.running[svc] {
				items = append(items, map[string]any{
					"metadata": map[string]any{"name": svc + "-pod"},
					"spec":     map[string]any{"containers": []any{map[string]any{"image": "ghcr.io/x/" + svc + ":" + f.versions[svc]}}},
					"status": map[string]any{"phase": "Running", "containerStatuses": []any{map[string]any{
						"ready": f.ready(svc), "imageID": "ghcr.io/x/" + svc + "@sha256:" + svc,
						"state":     map[string]any{"running": map[string]any{"startedAt": "2026-12-02T20:00:00Z"}},
						"lastState": map[string]any{"terminated": map[string]any{"reason": map[bool]string{true: "OOMKilled", false: "Error"}[f.lastOOM], "exitCode": 137, "startedAt": "2026-12-02T19:00:00Z"}},
					}}},
				})
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"items": items})
		case p == "/apis/discovery.k8s.io/v1/namespaces/"+f.ns+"/endpointslices":
			svc := strings.TrimPrefix(r.URL.Query().Get("labelSelector"), "kubernetes.io/service-name=")
			var endpoints []any
			if f.running[svc] {
				endpoints = append(endpoints, map[string]any{
					"conditions": map[string]any{"ready": !f.unrouted[svc]},
					"targetRef":  map[string]any{"kind": "Pod", "name": svc + "-pod"},
				})
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"items": []any{map[string]any{"endpoints": endpoints}}})
		case r.Method == http.MethodGet && (strings.HasPrefix(p, "/api/v1/namespaces/"+f.ns+"/secrets/") || strings.HasPrefix(p, "/api/v1/namespaces/"+f.ns+"/configmaps/")):
			name := p[strings.LastIndex(p, "/")+1:]
			s, ok := f.secrets[name]
			if !ok {
				http.Error(w, `{"reason":"NotFound"}`, http.StatusNotFound)
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"metadata": map[string]any{"name": name, "resourceVersion": s.ResourceVersion}, "data": s.Data})
		case r.Method == http.MethodPut && (strings.HasPrefix(p, "/api/v1/namespaces/"+f.ns+"/secrets/") || strings.HasPrefix(p, "/api/v1/namespaces/"+f.ns+"/configmaps/")):
			// ConfigMaps are kept beside the Secrets by name; their data
			// is plain text where a Secret's is base64.
			name := p[strings.LastIndex(p, "/")+1:]
			var s struct {
				Metadata struct {
					Name      string `json:"name"`
					Namespace string `json:"namespace"`
				} `json:"metadata"`
				Data map[string]string `json:"data"`
			}
			if err := json.NewDecoder(r.Body).Decode(&s); err != nil || s.Metadata.Name != name || s.Metadata.Namespace != f.ns {
				http.Error(w, fmt.Sprintf("bad secret %s: %v %+v", name, err, s.Metadata), http.StatusBadRequest)
				return
			}
			if f.secrets == nil {
				f.secrets = map[string]fakeSecret{}
			}
			old := f.secrets[name]
			if !reflect.DeepEqual(old.Data, s.Data) {
				f.rv++
				f.secrets[name] = fakeSecret{Data: s.Data, ResourceVersion: fmt.Sprint(f.rv)}
			}
			_ = json.NewEncoder(w).Encode(map[string]any{"metadata": map[string]any{"name": name, "resourceVersion": f.secrets[name].ResourceVersion}})
		case strings.HasPrefix(p, "/api/v1/namespaces/"+f.ns+"/services/"):
			_ = json.NewEncoder(w).Encode(map[string]any{"spec": map[string]any{"ports": []any{map[string]any{"port": 5432}}}})
		case strings.HasSuffix(p, "/log"):
			_, _ = fmt.Fprintf(w, "last %s lines\n", r.URL.Query().Get("tailLines"))
		default:
			http.Error(w, "unexpected "+p, http.StatusNotFound)
		}
	}))
}

func newGitRuntime(t *testing.T) (*GitRuntime, *fakeCluster, string) {
	t.Helper()
	// The runtime's own git (clone, commit, push into site.git) runs with
	// the test's isolation too, so nothing it starts outlives the test.
	testgit.Isolate(t)
	dir := t.TempDir()
	bare := filepath.Join(dir, "site.git")
	gitIn(t, dir, "init", "-q", "--bare", "-b", "master", bare)
	person := filepath.Join(dir, "person")
	gitIn(t, dir, "clone", "-q", bare, person)
	if err := SetCommitShort(person, "aaaa1111"); err != nil {
		t.Fatal(err)
	}
	for _, s := range Services {
		if err := SetRunning(person, s, true); err != nil {
			t.Fatal(err)
		}
	}
	// The site repository names its age recipient, as the install's Seal
	// leaves it; the private key stays with the test, as with the operator.
	ageKeyFile, recipient := ageKey(t, dir)
	if err := Seal(person, recipient, nil); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(person, "chart"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(person, "chart", "Chart.yaml"), []byte("version: aaaa1111\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "add", "-A")
	gitIn(t, person, "commit", "-q", "-m", "install")
	gitIn(t, person, "push", "-q", "origin", "master")

	f := &fakeCluster{ageKeyFile: ageKeyFile, bare: bare, ns: "statbus", versions: map[string]string{}, settings: map[string]string{}, running: map[string]bool{}, unrouted: map[string]bool{}, refusing: map[string]bool{}}
	f.apply(t)
	srv := f.server(t)
	t.Cleanup(srv.Close)
	t.Setenv("GIT_AUTHOR_NAME", "t")
	g := &GitRuntime{Upgrade: &Upgrade{
		Kube: NewKube(srv.URL, "token", srv.Client()), Namespace: "statbus", Repo: bare,
		RepoDir: filepath.Join(dir, "work"), GitOps: &fakeGitOps{}, Log: io.Discard, Timeout: 10 * time.Second,
		DataDir: filepath.Join(dir, "data"), Home: dir,
		Images:  func(v string) []string { return []string{"ghcr.io/x/db:" + v, "ghcr.io/x/app:" + v} },
		ProjDir: filepath.Join(dir, "statbus"),
	}}
	checkoutAt(t, g.ProjDir, "aaaa1111")
	// The fake cluster's pods report bare image IDs; they are their own
	// config digests.
	g.ImageConfigDigest = func(ref string) (string, error) { return ref[strings.LastIndex(ref, "@")+1:], nil }
	// The fake Service address <service>.<ns>.svc:<port> answers unless
	// the test marks the service refusing.
	g.Dial = func(address string) error {
		f.mu.Lock()
		defer f.mu.Unlock()
		svc, _, _ := strings.Cut(address, ".")
		if f.refusing[svc] || !f.running[svc] {
			return fmt.Errorf("dial %s: connection refused", address)
		}
		return nil
	}
	return g, f, person
}

// checkoutAt puts the pod's checkout at version as a checkout and
// ./sb config generate leave it: COMMIT_SHORT in .env and the version's
// chart under helm/statbus.
func checkoutAt(t *testing.T, projDir, version string) {
	t.Helper()
	chart := filepath.Join(projDir, "helm", "statbus")
	if err := os.MkdirAll(chart, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(chart, "Chart.yaml"), []byte("version: "+version+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(projDir, ".env"), []byte("COMMIT_SHORT="+version+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	writeCompose(t, projDir, "")
	// The site's own files, which config generate and the install leave
	// beside .env (SiteFiles).
	files := map[string]string{".env.config": "STATBUS_URL=https://site.example\n", ".env.credentials": "POSTGRES_ADMIN_PASSWORD=s3cret-value\n"}
	for _, name := range config.CaddyConfigFiles {
		files[filepath.Join("caddy", "config", name)] = "# " + name + " at " + version + "\n"
	}
	for rel, content := range files {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(projDir, rel)), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(projDir, rel), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// ageKey makes an age key pair in dir: the private key file (the
// operator's) and its public recipient (the site repository's .sops.yaml).
func ageKey(t *testing.T, dir string) (keyFile, recipient string) {
	t.Helper()
	for _, bin := range []string{"sops", "age-keygen"} {
		if _, err := exec.LookPath(bin); err != nil {
			t.Skip(bin + " not installed")
		}
	}
	keyFile = filepath.Join(dir, "age.key")
	if out, err := exec.Command("age-keygen", "-o", keyFile).CombinedOutput(); err != nil {
		t.Fatalf("age-keygen: %v %s", err, out)
	}
	pub, err := exec.Command("age-keygen", "-y", keyFile).Output()
	if err != nil {
		t.Fatal(err)
	}
	return keyFile, strings.TrimSpace(string(pub))
}

// writeCompose writes the checkout's docker-compose.yml with the chart's
// services, each with COMMIT_SHORT from .env, and app with appEnv besides
// (Compose environment lines, as a version adds a setting).
func writeCompose(t *testing.T, projDir, appEnv string) {
	t.Helper()
	var b strings.Builder
	b.WriteString("services:\n")
	for _, svc := range Services {
		fmt.Fprintf(&b, "  %s:\n    image: ghcr.io/x/%s:${COMMIT_SHORT}\n    environment:\n      COMMIT_SHORT: ${COMMIT_SHORT}\n", svc, svc)
		if svc == "app" && appEnv != "" {
			b.WriteString(appEnv)
		}
	}
	if err := os.WriteFile(filepath.Join(projDir, "docker-compose.yml"), []byte(b.String()), 0o644); err != nil {
		t.Fatal(err)
	}
}

// The kubelet names a pod's image by any repository digest the node stored
// it under (an unchanged image keeps an older tag's digest); the identity is
// the config digest, the same for every one of them.
func TestPodImageIDIsTheConfigDigestWhicheverRepositoryDigestTheKubeletReports(t *testing.T) {
	config := map[string]string{
		"zot:30500/ghcr/x/proxy@sha256:old": "sha256:cfg",
		"zot:30500/ghcr/x/proxy@sha256:new": "sha256:cfg",
	}
	resolve := func(ref string) (string, error) { return config[ref], nil }
	for _, kubelet := range []string{"zot:30500/ghcr/x/proxy@sha256:old", "zot:30500/ghcr/x/proxy@sha256:new"} {
		var p pod
		if err := json.Unmarshal([]byte(`{"metadata":{"name":"proxy-1"},"spec":{"containers":[{"image":"zot:30500/ghcr/x/proxy:bbbb2222"}]},"status":{"containerStatuses":[{"imageID":"`+kubelet+`"}]}}`), &p); err != nil {
			t.Fatal(err)
		}
		if s := podState("proxy", p, resolve); s.ImageID != "sha256:cfg" {
			t.Errorf("kubelet %s: ImageID %q, want sha256:cfg", kubelet, s.ImageID)
		}
	}
}

// Apply commits the running switches and returns once the workloads show
// them, waking on watch events: services off (no pod), then on again at the
// repository's version and ready.
func TestGitRuntimeApplyCommitsSwitchesAndWaitsForWorkloads(t *testing.T) {
	g, f, person := newGitRuntime(t)
	ctx := context.Background()
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest", "app", "worker"}, VerifyStoppedWithin: time.Second}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	data, _ := os.ReadFile(filepath.Join(person, ValuesFile))
	for _, want := range []string{"  rest: false", "  app: false", "  worker: false", "  db: true"} {
		if !strings.Contains(string(data), want) {
			t.Fatalf("pushed values lack %q:\n%s", want, data)
		}
	}
	if f.running["app"] || f.watches == 0 {
		t.Fatalf("app still running or no watch used (watches %d)", f.watches)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"rest", "app", "worker"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	if !f.running["app"] || f.versions["app"] != "aaaa1111" {
		t.Fatalf("app not back at aaaa1111: %v %v", f.running, f.versions)
	}
}

// Pull checks that the repository version's images are published, and
// reports a missing one as a pull failure without committing anything.
func TestGitRuntimeApplyPullRefusesMissingImage(t *testing.T) {
	g, _, _ := newGitRuntime(t)
	g.ImageExists = func(ref string) (bool, error) { return !strings.Contains(ref, "app:"), nil }
	err := g.Apply(context.Background(), upgrade.Desired{Pull: true})
	if err == nil || !strings.Contains(err.Error(), "image ghcr.io/x/app:aaaa1111 does not exist") {
		t.Fatalf("err = %v", err)
	}
}

// Observe, Logs and KilledForMemory read the pods: identity from the pod
// spec and status, health from readiness, the last exit from lastState.
func TestGitRuntimeObserveReadsPods(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	f.running["worker"] = false
	f.lastOOM = true
	ctx := context.Background()
	states, err := g.Observe(ctx, upgrade.ObserveQuery{})
	if err != nil {
		t.Fatal(err)
	}
	if len(states) != 4 {
		t.Fatalf("running states = %d, want 4 (worker stopped): %+v", len(states), states)
	}
	all, _ := g.Observe(ctx, upgrade.ObserveQuery{Stopped: true})
	if len(all) != 5 {
		t.Fatalf("all states = %d, want 5", len(all))
	}
	// A stopped service is what starting it runs, as Docker reports a
	// stopped container: its workload and the template's image identity.
	for _, s := range all {
		if s.Service != "worker" {
			continue
		}
		ref, _ := s.RequestedImage(ctx)
		id, err := s.DaemonImageID(ctx)
		if s.State != "exited" || s.ID != "deployment/worker" || ref != "ghcr.io/x/worker:aaaa1111" || err != nil || id != "ghcr.io/x/worker:aaaa1111" {
			t.Fatalf("stopped worker = %+v ref %q id %q %v", s, ref, id, err)
		}
	}
	db := states[0]
	ref, _ := db.RequestedImage(ctx)
	id, _ := db.DaemonImageID(ctx)
	if db.Service != "db" || db.State != "running" || !db.Healthy || ref != "ghcr.io/x/db:aaaa1111" || id != "sha256:db" {
		t.Fatalf("db state = %+v ref %q id %q", db, ref, id)
	}
	if h, err := g.Observe(ctx, upgrade.ObserveQuery{HealthOf: "db"}); err != nil || !h[0].Healthy {
		t.Fatalf("db health = %+v %v", h, err)
	}
	f.unrouted["db"] = true
	if h, err := g.Observe(ctx, upgrade.ObserveQuery{HealthOf: "db"}); err == nil || h[0].Healthy {
		t.Fatalf("db Ready but not a ready endpoint of its Service reported healthy: %+v %v", h, err)
	}
	f.unrouted["db"] = false
	f.refusing["db"] = true
	if h, err := g.Observe(ctx, upgrade.ObserveQuery{HealthOf: "db"}); err == nil || h[0].Healthy {
		t.Fatalf("db whose Service refuses connections reported healthy: %+v %v", h, err)
	}
	f.refusing["db"] = false
	if _, err := g.Observe(ctx, upgrade.ObserveQuery{HealthOf: "worker"}); err == nil {
		t.Fatal("a stopped worker reported healthy")
	}
	if out, err := g.Logs(ctx, "db", 200); err != nil || out != "last 200 lines\n" {
		t.Fatalf("logs = %q %v", out, err)
	}
	exit, ok := g.KilledForMemory(ctx, "db")
	if !ok || !exit.OOMKilled || exit.ExitCode != 137 || !exit.Running {
		t.Fatalf("exit = %+v ok %v", exit, ok)
	}
	pg, snaps := g.DataPaths()
	if pg != filepath.Join(g.DataDir, "pgdata") || snaps != upgrade.SnapshotRoot(g.Home) {
		t.Fatalf("data paths = %s %s", pg, snaps)
	}
}

// The support bundle's service sections in the pod are the cluster's: each
// service's pods with phase, readiness and image, a stopped service named as
// having no pod, and each running service's recent log lines.
func TestGitRuntimeServiceSectionsReadPods(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	f.running["worker"] = false
	sections := g.ServiceSections(context.Background())
	var titles []string
	bodies := map[string]string{}
	for _, s := range sections {
		titles = append(titles, s.Title)
		bodies[s.Title] = s.Body
	}
	ns := g.Namespace
	want := []string{"kubectl -n " + ns + " get pods"}
	for _, svc := range Services {
		want = append(want, "kubectl -n "+ns+" logs "+svc+" (tail 200)")
	}
	want = append(want, upgrade.UpgraderJournalTitle)
	if strings.Join(titles, "|") != strings.Join(want, "|") {
		t.Fatalf("titles = %q, want %q", titles, want)
	}
	pods := bodies[want[0]]
	if !strings.Contains(pods, "db: db-pod Running ready 1/1 restarts 0 ghcr.io/x/db:aaaa1111\n") ||
		!strings.Contains(pods, "worker: no pod\n") {
		t.Fatalf("pods section =\n%s", pods)
	}
	if got := bodies["kubectl -n "+ns+" logs db (tail 200)"]; got != "last 200 lines\n" {
		t.Fatalf("db logs section = %q", got)
	}
	if got := bodies["kubectl -n "+ns+" logs worker (tail 200)"]; !strings.Contains(got, "could not read the logs: worker has no pod") {
		t.Fatalf("worker logs section = %q", got)
	}
}

// The pod's bundle carries the upgrader's journal as a server's does: the
// upgrader units' lines from the supervisor's journal on the home volume,
// as journalctl shows them, with inline secrets redacted (ap7ydw).
func TestGitRuntimeServiceSectionsReadTheSupervisorJournal(t *testing.T) {
	g, _, _ := newGitRuntime(t)
	t.Setenv("HOME", t.TempDir())
	j, err := supervisor.OpenJournal(supervisor.JournalPath(), 1<<20, nil)
	if err != nil {
		t.Fatal(err)
	}
	j.Unit("statbus-upgrader@statbus.service", "sb", 7, "upgrade 3 failed, token=abc123")
	j.Unit("other.service", "other", 8, "not the upgrader")
	if err := j.Close(); err != nil {
		t.Fatal(err)
	}
	var journal []string
	for _, s := range g.ServiceSections(context.Background()) {
		if s.Title == upgrade.UpgraderJournalTitle {
			journal = append(journal, s.Body)
		}
	}
	if len(journal) != 1 {
		t.Fatalf("%d journal sections, want 1", len(journal))
	}
	lines := strings.Split(strings.TrimSuffix(journal[0], "\n"), "\n")
	if len(lines) != 1 || !strings.HasSuffix(lines[0], " sb[7]: upgrade 3 failed, token=***REDACTED***") {
		t.Fatalf("journal section =\n%s", journal[0])
	}
}

// The upgrade's last action moves the upgrader pod to its version's
// statbus-upgrader image, by digest, in one commit; a version whose frame
// did not change has the same digest, so no commit and the pod stays; a
// version without a published frame fails, the site unchanged (0edbym).
func TestGitRuntimeSettleUpgraderNamesTheVersionsFrameByDigest(t *testing.T) {
	g, _, person := newGitRuntime(t)
	ctx := context.Background()
	changed, kept := "sha256:"+strings.Repeat("b", 64), "sha256:"+strings.Repeat("b", 64)
	frames := map[string]string{
		"ghcr.io/x/statbus-upgrader:bbbb2222": changed,
		"ghcr.io/x/statbus-upgrader:cccc3333": kept,
	}
	g.Registry = "ghcr.io/x"
	g.ImageDigest = func(ref string) (string, error) {
		if d, ok := frames[ref]; ok {
			return d, nil
		}
		return "", fmt.Errorf("%s is not in the registry (HTTP 404)", ref)
	}
	head := func() string { return gitIn(t, person, "ls-remote", "origin", "master") }

	checkoutAt(t, g.ProjDir, "bbbb2222")
	if err := g.SettleUpgrader(ctx); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if got, _ := UpgraderDigest(person); got != changed {
		t.Fatalf("upgraderDigest at bbbb2222 = %q, want %q", got, changed)
	}
	if msg := gitIn(t, person, "log", "-1", "--format=%s"); strings.TrimSpace(msg) != "upgrade: statbus-upgrader at bbbb2222" {
		t.Fatalf("last commit %q", msg)
	}

	checkoutAt(t, g.ProjDir, "cccc3333")
	before := head()
	if err := g.SettleUpgrader(ctx); err != nil {
		t.Fatal(err)
	}
	if after := head(); after != before {
		t.Fatalf("an unchanged frame committed: %s -> %s", before, after)
	}

	checkoutAt(t, g.ProjDir, "dddd4444")
	if err := g.SettleUpgrader(ctx); err == nil || !strings.Contains(err.Error(), "statbus-upgrader:dddd4444") {
		t.Fatalf("a version without its frame settled: %v", err)
	}
	if after := head(); after != before {
		t.Fatalf("a missing frame committed: %s -> %s", before, after)
	}
}

// A start waits for its pods' readiness within Timeout plus HealthyWithin,
// the span a server gives `docker compose up -d` and the health wait after
// it: a database whose first boot keeps it not ready past Timeout starts
// when the caller gives it time to become healthy (eqhs2j), and fails
// within Timeout when it does not.
func TestGitRuntimeStartWaitsHealthyWithinForASlowBoot(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	ctx := context.Background()
	holdNotReady := func(d time.Duration) {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.readyAt = map[string]time.Time{"db": time.Now().Add(d)}
	}

	// Not ready for far longer than the Timeout, however long the push and
	// sync take on a loaded machine (a 1 s hold became ready before the
	// wait began under 6 parallel runs, 2026-12-20).
	holdNotReady(time.Hour)
	err := g.Apply(ctx, upgrade.Desired{Start: []string{"db"}, Recreate: true, Timeout: 300 * time.Millisecond})
	if err == nil || !strings.Contains(err.Error(), "not applied within 300ms") {
		t.Fatalf("start without HealthyWithin = %v, want not applied within the Timeout", err)
	}

	holdNotReady(time.Second)
	start := time.Now()
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"db"}, Recreate: true, Timeout: 300 * time.Millisecond, HealthyWithin: 3 * time.Second}); err != nil {
		t.Fatalf("start with HealthyWithin = %v, want the database started once ready", err)
	}
	if waited := time.Since(start); waited < 900*time.Millisecond {
		t.Fatalf("start returned after %s, before the database was ready", waited)
	}
}

// A recreating start gives each started service the settings the checkout's
// .env gives it, as Docker Compose recreates a container from .env: an
// upgrade whose target adds a setting puts it in the app's Secret, and the
// rollback to the source takes it out again. The commit records the
// Secret's version (<svc>Settings), which the chart puts on the pods, and
// it stays the same when the settings do (9ffe6m).
func TestGitRuntimeRecreateWritesTheCheckoutsSettings(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	ctx := context.Background()
	settingsValue := func() string {
		t.Helper()
		data, err := os.ReadFile(filepath.Join(g.RepoDir, ValuesFile))
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range strings.Split(string(data), "\n") {
			if v, ok := strings.CutPrefix(l, "appSettings: "); ok {
				return strings.Trim(v, `"`)
			}
		}
		return ""
	}
	startApp := func() {
		t.Helper()
		if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"app"}}); err != nil {
			t.Fatal(err)
		}
		if err := g.Apply(ctx, upgrade.Desired{Start: []string{"app"}, Recreate: true}); err != nil {
			t.Fatal(err)
		}
	}

	checkoutAt(t, g.ProjDir, "bbbb2222")
	writeCompose(t, g.ProjDir, "      NEW_SETTING: ${NEW_SETTING}\n")
	if err := os.WriteFile(filepath.Join(g.ProjDir, ".env"), []byte("COMMIT_SHORT=bbbb2222\nNEW_SETTING=on\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	startApp()
	if env := f.env(t, "app"); env["NEW_SETTING"] != "on" || env["COMMIT_SHORT"] != "bbbb2222" {
		t.Fatalf("app settings at the target = %v, want NEW_SETTING=on at bbbb2222", env)
	}
	target := settingsValue()
	if target == "" || target != f.secrets["statbus-env-app"].ResourceVersion {
		t.Fatalf("appSettings = %q, want the Secret's resourceVersion %q", target, f.secrets["statbus-env-app"].ResourceVersion)
	}

	startApp()
	if again := settingsValue(); again != target {
		t.Fatalf("appSettings moved from %s to %s with the same settings", target, again)
	}

	checkoutAt(t, g.ProjDir, "aaaa1111")
	startApp()
	if env := f.env(t, "app"); len(env) != 1 || env["COMMIT_SHORT"] != "aaaa1111" {
		t.Fatalf("app settings after the rollback = %v, want only the source's COMMIT_SHORT=aaaa1111", env)
	}
	if back := settingsValue(); back == target {
		t.Fatalf("appSettings stayed %s after the source's settings were written", back)
	}
}

// A recreating start writes the checkout's settings to every copy derived
// from it, as the pod's checkout is the site's one home of its settings
// (skjn5m): the services' Secrets, statbus-project-files,
// statbus-caddy-config, and their sealed copies in the site repository,
// sealed with the public key alone, in the commit that records them. A new
// Caddyfile replaces the proxy pod, as Compose recreates the proxy from it.
func TestGitRuntimeRecreateWritesAndSealsTheSitesFiles(t *testing.T) {
	g, f, person := newGitRuntime(t)
	ctx := context.Background()
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(t.TempDir(), "none")) // the pod holds no private key
	checkoutAt(t, g.ProjDir, "bbbb2222")
	writeCompose(t, g.ProjDir, "      NEW_SETTING: ${NEW_SETTING}\n")
	if err := os.WriteFile(filepath.Join(g.ProjDir, ".env"), []byte("COMMIT_SHORT=bbbb2222\nNEW_SETTING=on\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: Services, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	projectFiles := f.secrets["statbus-project-files"].Data
	caddy := f.secrets["statbus-caddy-config"].Data
	f.mu.Unlock()
	if env, _ := base64.StdEncoding.DecodeString(projectFiles[".env"]); !strings.Contains(string(env), "NEW_SETTING=on") {
		t.Fatalf("Secret statbus-project-files .env = %q, want the checkout's NEW_SETTING=on", env)
	}
	if caddy["Caddyfile"] != "# Caddyfile at bbbb2222\n" {
		t.Fatalf("ConfigMap statbus-caddy-config Caddyfile = %q, want the checkout's", caddy["Caddyfile"])
	}

	// The repository's sealed copies are the cluster's, in the same commit
	// as the version and settings, and the operator's key opens them.
	gitIn(t, person, "pull", "-q")
	files := gitIn(t, person, "show", "--name-only", "--format=", "HEAD")
	for _, want := range []string{"objects/project-files.sops.json", "objects/caddy-config.json", "objects/env-app.sops.json", "values-site.yaml"} {
		if !strings.Contains(files, want) {
			t.Fatalf("the recreating commit changed %q, want %s among them", files, want)
		}
	}
	t.Setenv("SOPS_AGE_KEY_FILE", f.ageKeyFile)
	objs, err := Unseal(person)
	if err != nil {
		t.Fatal(err)
	}
	sealed := map[string]map[string]string{}
	for _, o := range objs {
		var m struct {
			Metadata struct{ Name string } `json:"metadata"`
			Data     map[string]string     `json:"data"`
		}
		if err := json.Unmarshal(o, &m); err != nil {
			t.Fatal(err)
		}
		sealed[m.Metadata.Name] = m.Data
	}
	if !reflect.DeepEqual(sealed["statbus-project-files"], projectFiles) || !reflect.DeepEqual(sealed["statbus-caddy-config"], caddy) {
		t.Fatalf("the sealed project files and Caddy config differ from the cluster's")
	}
	f.mu.Lock()
	appEnv := f.secrets["statbus-env-app"].Data
	f.mu.Unlock()
	if !reflect.DeepEqual(sealed["statbus-env-app"], appEnv) {
		t.Fatalf("sealed statbus-env-app = %v, want the cluster's %v", sealed["statbus-env-app"], appEnv)
	}

	// Unchanged settings: no sealed object changes.
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(t.TempDir(), "none"))
	proxyBefore, _ := ServiceSettings(person, "proxy")
	before := gitIn(t, person, "rev-parse", "HEAD")
	if err := g.Apply(ctx, upgrade.Desired{Start: Services, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if out := gitIn(t, person, "diff", "--name-only", before, "HEAD", "--", ObjectsDir); out != "" {
		t.Fatalf("a recreate with the same settings changed sealed objects: %s", out)
	}

	// A new Caddyfile alone: the proxy's settings move, so its pod is
	// replaced and serves it.
	if err := os.WriteFile(filepath.Join(g.ProjDir, "caddy", "config", "Caddyfile"), []byte("# a new Caddyfile\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"proxy"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if after, _ := ServiceSettings(person, "proxy"); after == proxyBefore {
		t.Fatalf("proxySettings stayed %q with a new Caddyfile", after)
	}
	if files := gitIn(t, person, "show", "--name-only", "--format=", "HEAD"); !strings.Contains(files, "objects/caddy-config.json") {
		t.Fatalf("the new Caddyfile's commit changed %q, want objects/caddy-config.json", files)
	}
}

// A recreate at the version the workload already runs changes only its
// settings: the start waits until the workload carries them, since until
// then its ready pods are the ones the new settings replace (flux box
// 2026-12-18 01:42: the first start's db restarted under its migrations).
func TestGitRuntimeRecreateAtTheSameVersionWaitsForTheSettings(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	ctx := context.Background()
	f.mu.Lock()
	f.lag = 3
	f.mu.Unlock()
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"db"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	want := f.secrets["statbus-env-db"].ResourceVersion
	if f.lag != 0 || f.settings["db"] != want {
		t.Fatalf("start returned with the cluster at settings %q (%d watches still to apply), want %q applied", f.settings["db"], f.lag, want)
	}
}

// The site repository follows the checkout as Docker Compose does: a
// recreating start commits the checkout's version and chart together with
// the switches, and the workloads come up at that version; a stop or a
// plain start leaves the version alone. A rollback is the same move back,
// once the checkout is at the source again.
func TestGitRuntimeRecreateFollowsTheCheckout(t *testing.T) {
	g, f, person := newGitRuntime(t)
	ctx := context.Background()
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest", "app", "worker"}}); err != nil {
		t.Fatal(err)
	}
	checkoutAt(t, g.ProjDir, "bbbb2222")
	gitIn(t, person, "pull", "-q")
	if v, _ := CommitShort(person); v != "aaaa1111" {
		t.Fatalf("a stop moved the version to %q", v)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"rest", "app", "worker"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if v, _ := CommitShort(person); v != "bbbb2222" {
		t.Fatalf("version %q after a recreating start, want the checkout's bbbb2222", v)
	}
	if chart, _ := os.ReadFile(filepath.Join(person, "chart", "Chart.yaml")); string(chart) != "version: bbbb2222\n" {
		t.Fatalf("chart %q, want the checkout's", chart)
	}
	if files := gitIn(t, person, "show", "--name-only", "--format=", "HEAD"); files != "chart/Chart.yaml\nobjects/caddy-config.json\nobjects/custom-certs.sops.json\nobjects/env-app.sops.json\nobjects/env-rest.sops.json\nobjects/env-worker.sops.json\nobjects/project-files.sops.json\nvalues-site.yaml" {
		t.Fatalf("one commit carries version, chart, switches and the settings it wrote; it changed %q", files)
	}
	if !f.running["app"] || f.versions["app"] != "bbbb2222" {
		t.Fatalf("app not up at bbbb2222: %v %v", f.running, f.versions)
	}

	// Back to the source: the checkout returns, the next recreate follows.
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest", "app", "worker"}}); err != nil {
		t.Fatal(err)
	}
	checkoutAt(t, g.ProjDir, "aaaa1111")
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"rest", "app", "worker"}}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if v, _ := CommitShort(person); v != "bbbb2222" {
		t.Fatalf("a plain start (resume as they are) moved the version to %q", v)
	}
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest", "app", "worker"}}); err != nil {
		t.Fatal(err)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"rest", "app", "worker"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	if v, _ := CommitShort(person); v != "aaaa1111" || f.versions["app"] != "aaaa1111" {
		t.Fatalf("after the return: repository %q, app %q, want aaaa1111", v, f.versions["app"])
	}
}

// ProcureSb reads ./sb from statbus-sb:<short> in the site's registry.
func TestGitRuntimeProcureSbReadsTheSiteRegistry(t *testing.T) {
	g, _, _ := newGitRuntime(t)
	g.Registry = "127.0.0.1:1/statbus"
	err := g.ProcureSb("bbbb2222", "", filepath.Join(t.TempDir(), "sb"))
	if err == nil || !strings.Contains(err.Error(), "127.0.0.1:1") {
		t.Fatalf("err = %v, want the site registry asked", err)
	}
}

// Discovery offers a version only when every image it runs is in the site's
// registry; the pod has no docker, so the check is the registry API.
func TestGitRuntimeImagesPublishedAsksTheSiteRegistry(t *testing.T) {
	g, _, _ := newGitRuntime(t)
	var asked []string
	g.ImageExists = func(ref string) (bool, error) { asked = append(asked, ref); return true, nil }
	if !g.ImagesPublished(context.Background(), "bbbb2222") {
		t.Fatal("all images present, want published")
	}
	if want := g.Images("bbbb2222"); strings.Join(asked, " ") != strings.Join(want, " ") {
		t.Fatalf("asked %v, want %v", asked, want)
	}
	g.ImageExists = func(ref string) (bool, error) { return !strings.Contains(ref, "app:"), nil }
	if g.ImagesPublished(context.Background(), "bbbb2222") {
		t.Fatal("app image missing, want not published")
	}
}

// Before migrations the clients that run are switched off, and a second
// call finds none left to stop.
func TestGitRuntimeQuiesceClientsStopsTheRunningClients(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	ctx := context.Background()
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest"}, VerifyStoppedWithin: time.Second}); err != nil {
		t.Fatal(err)
	}
	stopped, err := g.QuiesceClients(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Join(stopped, " ") != "worker app" || f.running["app"] || f.running["worker"] || !f.running["db"] {
		t.Fatalf("stopped %v, running %v; want worker app stopped, db on", stopped, f.running)
	}
	if again, err := g.QuiesceClients(ctx); err != nil || len(again) != 0 {
		t.Fatalf("second quiesce stopped %v (%v), want none", again, err)
	}
}

// The kubelet's imageID forms become the sha256:<hex> identity the upgrader
// records and compares.
func TestImmutableImageIDFromKubeletForms(t *testing.T) {
	const d = "sha256:5ce030c153500fe90ba157da4da8ba99ab51d3bc7b95e071bd0b544b67a632f7"
	for raw, want := range map[string]string{
		"docker.io/postgrest/postgrest@" + d:                             d,
		"ghcr.io/statisticsnorway/statbus-db@" + d:                       d,
		"116.203.199.176:30500/ghcr/statisticsnorway/statbus-app@" + d:   d,
		"docker-pullable://ghcr.io/statisticsnorway/statbus-worker@" + d: d,
		d: d,
	} {
		if got := immutableImageID(raw); got != want {
			t.Errorf("%s: %s, want %s", raw, got, want)
		}
	}
}

// The source era's rendered images are what the checkout's configuration
// runs, as Docker Compose renders them from the checkout's .env: each
// serving workload's image at the checkout's version, which a recreating
// start commits to the site repository, also for a service switched off.
// A rollback restores the checkout before the site repository: the
// workloads still name the target then, and the rendered images name the
// source (box walk 2026-12-05: the target's images read as a mixed era).
func TestGitRuntimeRenderedServingImagesFollowTheCheckout(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	f.running["worker"] = false
	checkoutAt(t, g.ProjDir, "bbbb2222")
	images, err := g.RenderedServingImages(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, svc := range []string{"app", "worker", "rest", "proxy"} {
		if want := "ghcr.io/x/" + svc + ":bbbb2222"; images[svc] != want {
			t.Errorf("%s: %q, want %q", svc, images[svc], want)
		}
	}
}

// PostgREST is reached on the rest Service; its readiness is the rest pod's
// readiness probe (admin /ready) together with the Service routing to it.
func TestGitRuntimePostgRESTThroughTheRestService(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	if u, err := g.PostgRESTHealthURL(); err != nil || u != "http://rest.statbus.svc:5432/rpc/auth_status" {
		t.Fatalf("health URL = %q %v", u, err)
	}
	if s, err := g.ProbePostgRESTReady(nil); err != nil || s != 200 {
		t.Fatalf("ready rest: %d %v", s, err)
	}
	f.unrouted["rest"] = true
	if s, err := g.ProbePostgRESTReady(nil); err != nil || s != 503 {
		t.Fatalf("rest not yet an endpoint: %d %v, want 503", s, err)
	}
	f.unrouted["rest"] = false
	f.running["rest"] = false
	if _, err := g.ProbePostgRESTReady(nil); err == nil {
		t.Fatal("stopped rest probed ready or not-ready instead of unreachable")
	}
}

// While the workloads have not settled, the wait ends a sync the GitOps
// tool still runs on a revision other than the one pushed (a hook that never
// ends), so the pushed commit can be applied; it asks once.
func TestGitRuntimeAwaitEndsASyncStuckOnAnOlderRevision(t *testing.T) {
	g, f, _ := newGitRuntime(t)
	gitops := &fakeGitOps{stuck: "0ld5tuck"}
	g.GitOps = gitops
	var log strings.Builder
	g.Log = &log
	f.lag = 3
	if err := g.Apply(context.Background(), upgrade.Desired{Stop: []string{"rest"}, VerifyStoppedWithin: 10 * time.Second}); err != nil {
		t.Fatal(err)
	}
	if len(gitops.unsticks) != 1 || gitops.unsticks[0] != g.pushed || g.pushed == "" {
		t.Fatalf("Unstick calls %v, want one for the pushed %q", gitops.unsticks, g.pushed)
	}
	if !strings.Contains(log.String(), "Ended the GitOps tool's sync of 0ld5tuck") {
		t.Fatalf("log lacks the ended sync:\n%s", log.String())
	}
}

// Argo CD's Unstick terminates a running operation only when it syncs a
// revision other than the desired one.
func TestArgoUnstickTerminatesOnlyASyncOfAnotherRevision(t *testing.T) {
	for _, c := range []struct {
		phase, rev, desired, ended string
	}{
		{"Running", "old", "new", "old"},
		{"Running", "new", "new", ""},
		{"Succeeded", "old", "new", ""},
	} {
		patched := false
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method == http.MethodPatch {
				b, _ := io.ReadAll(r.Body)
				patched = strings.Contains(string(b), `"phase":"Terminating"`)
				_, _ = fmt.Fprintln(w, `{}`)
				return
			}
			_, _ = fmt.Fprintf(w, `{"status":{"operationState":{"phase":%q,"operation":{"sync":{"revision":%q}}}}}`, c.phase, c.rev)
		}))
		a := ArgoCD{Kube: NewKube(srv.URL, "token", srv.Client()), Namespace: "argocd", App: "statbus"}
		ended, err := a.Unstick(c.desired)
		srv.Close()
		if err != nil || ended != c.ended || patched != (c.ended != "") {
			t.Errorf("%+v: ended %q patched %v err %v", c, ended, patched, err)
		}
	}
}

// A recreate whose commit never reached the site repository (the pod ended
// after writing the Secrets, here the push refused) leaves the cluster's
// settings ahead of the sealed copies. The next recreate writes the same
// Secrets, whose resourceVersions no longer move, and still seals them:
// the repository has not recorded those versions.
func TestGitRuntimeRecreateResealsAfterACommitThatNeverLanded(t *testing.T) {
	g, f, person := newGitRuntime(t)
	ctx := context.Background()
	t.Setenv("SOPS_AGE_KEY_FILE", filepath.Join(t.TempDir(), "none"))
	checkoutAt(t, g.ProjDir, "bbbb2222")
	if err := os.WriteFile(filepath.Join(g.ProjDir, ".env"), []byte("COMMIT_SHORT=bbbb2222\nNEW_SETTING=on\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	hook := filepath.Join(f.bare, "hooks", "pre-receive")
	if err := os.WriteFile(hook, []byte("#!/bin/sh\nexit 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: Services, Recreate: true}); err == nil {
		t.Fatal("the refused push was not reported")
	}
	if err := os.Remove(hook); err != nil {
		t.Fatal(err)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: Services, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	t.Setenv("SOPS_AGE_KEY_FILE", f.ageKeyFile)
	objs, err := Unseal(person)
	if err != nil {
		t.Fatal(err)
	}
	sealed := map[string]map[string]string{}
	for _, o := range objs {
		var m struct {
			Metadata struct{ Name string } `json:"metadata"`
			Data     map[string]string     `json:"data"`
		}
		if err := json.Unmarshal(o, &m); err != nil {
			t.Fatal(err)
		}
		sealed[m.Metadata.Name] = m.Data
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, name := range []string{"statbus-project-files", "statbus-caddy-config", "statbus-env-app"} {
		if !reflect.DeepEqual(sealed[name], f.secrets[name].Data) {
			t.Fatalf("sealed %s differs from the cluster's", name)
		}
	}
}
