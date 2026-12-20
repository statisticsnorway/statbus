package k8s

import (
	"bytes"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"

	"github.com/statisticsnorway/statbus/cli/internal/dbdump"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// Flux renders the chart with the site's values files only (the
// HelmRelease's valuesFiles replace the chart's values.yaml), so every value
// the pods need has its default in the templates. The upgrader pod reads
// the registry with statbus-sb:<commit> from STATBUS_REGISTRY; the flux box
// walk of 2026-12-05 rendered it empty and the first start stopped there.
func TestChartRendersTheUpgraderRegistryWithoutTheChartValues(t *testing.T) {
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	chart := filepath.Join(t.TempDir(), "statbus")
	if out, err := exec.Command("cp", "-R", "../../../helm/statbus", chart).CombinedOutput(); err != nil {
		t.Fatalf("copy the chart: %v %s", err, out)
	}
	if err := os.Remove(filepath.Join(chart, "values.yaml")); err != nil {
		t.Fatal(err)
	}
	site := filepath.Join(t.TempDir(), "values-site.yaml")
	if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
postgrestImage: "postgrest/postgrest:v16.6"
upgrader:
  repo: "ssh://git.example.org/site.git"
  gitops: "flux"
  siteURL: "https://statbus.example.org"
`), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("helm", "template", "statbus", chart, "-f", site).CombinedOutput()
	if err != nil {
		t.Fatalf("helm template: %v\n%s", err, out)
	}
	// The upgrader pod runs its version's frame by digest (upgraderDigest).
	if image := "image: ghcr.io/statisticsnorway/statbus-upgrader@sha256:" + strings.Repeat("c", 64); !strings.Contains(string(out), image) {
		t.Fatalf("the upgrader pod does not run %s:\n%s", image, out)
	}
	want := `- {name: STATBUS_REGISTRY, value: "ghcr.io/statisticsnorway"}`
	for _, line := range strings.Split(string(out), "\n") {
		if strings.Contains(line, "name: STATBUS_REGISTRY") {
			if strings.TrimSpace(line) != want {
				t.Fatalf("upgrader env: %s, want %s", strings.TrimSpace(line), want)
			}
			return
		}
	}
	t.Fatalf("the upgrader pod has no STATBUS_REGISTRY:\n%s", out)
}

// A recreating start moves only the services it starts, as Docker Compose's
// `up --no-deps db` recreates the database container alone: the upgrade
// starts the database at the target first, and app, worker and proxy keep
// the source's version until they are started at the target. The chart
// renders each service at its own version (<svc>CommitShort, else
// commitShort). The box walk of 2026-12-05 moved every workload with the
// database, so a rollback saw a stopped app at the target beside a source
// proxy and refused the era as mixed.
func TestDatabaseRecreateRendersOnlyTheDatabaseAtTheTarget(t *testing.T) {
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	g, _, person := newGitRuntime(t)
	ctx := context.Background()
	if err := g.Apply(ctx, upgrade.Desired{Stop: []string{"rest", "app", "worker", "db"}}); err != nil {
		t.Fatal(err)
	}
	checkoutAt(t, g.ProjDir, "bbbb2222")
	chart := filepath.Join(g.ProjDir, "helm", "statbus")
	if err := os.RemoveAll(chart); err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("cp", "-R", "../../../helm/statbus", chart).CombinedOutput(); err != nil {
		t.Fatalf("copy the chart: %v %s", err, out)
	}
	if err := g.Apply(ctx, upgrade.Desired{Start: []string{"db"}, Recreate: true}); err != nil {
		t.Fatal(err)
	}
	gitIn(t, person, "pull", "-q")
	site := filepath.Join(t.TempDir(), "site.yaml")
	if err := os.WriteFile(site, []byte(`postgrestImage: "postgrest/postgrest:v16.6"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
upgrader:
  repo: "ssh://git.example.org/site.git"
  siteURL: "https://statbus.example.org"
`), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("helm", "template", "statbus", filepath.Join(person, "chart"),
		"-f", filepath.Join(person, ValuesFile), "-f", site).CombinedOutput()
	if err != nil {
		t.Fatalf("helm template: %v\n%s", err, out)
	}
	got := map[string]string{}
	for _, line := range strings.Split(string(out), "\n") {
		ref, ok := strings.CutPrefix(strings.TrimSpace(line), "image: ghcr.io/statisticsnorway/statbus-")
		if !ok {
			continue
		}
		svc, tag, _ := strings.Cut(ref, ":")
		got[svc] = tag
	}
	want := map[string]string{"db": "bbbb2222", "app": "aaaa1111", "worker": "aaaa1111", "proxy": "aaaa1111"}
	for svc, tag := range want {
		if got[svc] != tag {
			t.Errorf("%s renders at %q, want %q (all: %v)", svc, got[svc], tag, got)
		}
	}
}

// Every StatBus pod runs Linux containers, so it is placed on Linux nodes
// only. A cluster may also have Windows nodes for other applications, and
// the scheduler would place a pod without this selector on one, where its
// Linux image cannot start (owner 2026-12-20).
func TestEveryPodIsPlacedOnLinuxNodes(t *testing.T) {
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	site := filepath.Join(t.TempDir(), "values-site.yaml")
	if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
postgrestImage: "postgrest/postgrest:v16.6"
upgrader:
  repo: "ssh://git.example.org/site.git"
  siteURL: "https://statbus.example.org"
egressProxy:
  enabled: true
  upgraderEgress:
    - to: [{ipBlock: {cidr: 10.0.0.1/32}}]
      ports: [{protocol: TCP, port: 6443}]
`), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("helm", "template", "statbus", "../../../helm/statbus", "-f", site).CombinedOutput()
	if err != nil {
		t.Fatalf("helm template: %v\n%s", err, out)
	}
	type workload struct {
		Kind     string `yaml:"kind"`
		Metadata struct {
			Name string `yaml:"name"`
		} `yaml:"metadata"`
		Spec struct {
			Template struct {
				Spec struct {
					NodeSelector map[string]string `yaml:"nodeSelector"`
				} `yaml:"spec"`
			} `yaml:"template"`
		} `yaml:"spec"`
	}
	dec := yaml.NewDecoder(bytes.NewReader(out))
	pods := []string{}
	for {
		var w workload
		if err := dec.Decode(&w); err == io.EOF {
			break
		} else if err != nil {
			t.Fatalf("decode the rendered chart: %v", err)
		}
		switch w.Kind {
		case "Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob":
		default:
			continue
		}
		pods = append(pods, w.Metadata.Name)
		if got := w.Spec.Template.Spec.NodeSelector["kubernetes.io/os"]; got != "linux" {
			t.Errorf("%s %s: nodeSelector kubernetes.io/os is %q, want linux", w.Kind, w.Metadata.Name, got)
		}
	}
	if len(pods) < 7 {
		t.Fatalf("rendered %d workloads %v, want db, rest, app, worker, proxy, upgrader and egress", len(pods), pods)
	}
}

// Scheduled pg_dump backups live where a server keeps them, the checkout's
// dbdumps/ (dbdump.DumpsDir), on their own volume db-backups, apart from the
// upgrade snapshots on db-snapshots: a full backup disk never stops an
// upgrade's snapshot (owner decision 2026-12-20).
func TestBackupsHaveTheirOwnVolumeAtTheServersPath(t *testing.T) {
	g := &GitRuntime{Upgrade: &Upgrade{ProjDir: "/home/statbus/statbus", Home: "/home/statbus"}}
	if got, want := g.DumpsDir(), dbdump.DumpsDir("/home/statbus/statbus"); got != want {
		t.Fatalf("DumpsDir = %s, want the server's %s", got, want)
	}
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	site := filepath.Join(t.TempDir(), "values-site.yaml")
	if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
postgrestImage: "postgrest/postgrest:v16.6"
db: {snapshotsStorage: 41Gi, backupsStorage: 42Gi}
upgrader:
  repo: "ssh://git.example.org/site.git"
  siteURL: "https://statbus.example.org"
`), 0o644); err != nil {
		t.Fatal(err)
	}
	out, err := exec.Command("helm", "template", "statbus", "../../../helm/statbus", "-f", site).CombinedOutput()
	if err != nil {
		t.Fatalf("helm template: %v\n%s", err, out)
	}
	claims := map[string]string{}
	var upgrader map[string]any
	dec := yaml.NewDecoder(bytes.NewReader(out))
	for {
		var doc map[string]any
		if err := dec.Decode(&doc); err == io.EOF {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		meta, _ := doc["metadata"].(map[string]any)
		switch {
		case doc["kind"] == "PersistentVolumeClaim":
			spec := doc["spec"].(map[string]any)
			claims[meta["name"].(string)] = spec["resources"].(map[string]any)["requests"].(map[string]any)["storage"].(string)
		case doc["kind"] == "Deployment" && meta["name"] == "statbus-upgrader":
			upgrader = doc
		}
	}
	if claims["db-backups"] != "42Gi" || claims["db-snapshots"] != "41Gi" {
		t.Fatalf("claims %v, want db-backups 42Gi (db.backupsStorage) and db-snapshots 41Gi (db.snapshotsStorage)", claims)
	}
	pod := upgrader["spec"].(map[string]any)["template"].(map[string]any)["spec"].(map[string]any)
	volClaim := map[string]string{}
	for _, v := range pod["volumes"].([]any) {
		v := v.(map[string]any)
		if pvc, ok := v["persistentVolumeClaim"].(map[string]any); ok {
			volClaim[v["name"].(string)] = pvc["claimName"].(string)
		}
	}
	mounts := map[string]string{}
	for _, m := range pod["containers"].([]any)[0].(map[string]any)["volumeMounts"].([]any) {
		m := m.(map[string]any)
		if c, ok := volClaim[m["name"].(string)]; ok {
			mounts[c] = m["mountPath"].(string)
		}
	}
	if mounts["db-backups"] != g.DumpsDir() || mounts["db-snapshots"] != upgrade.SnapshotRoot("/home/statbus") {
		t.Fatalf("upgrader mounts %v, want db-backups at %s and db-snapshots at %s", mounts, g.DumpsDir(), upgrade.SnapshotRoot("/home/statbus"))
	}
	// db-backups' mount point lies inside the checkout: the checkout is made
	// first, as the pod's user, by an init container on the home volume, so
	// the container runtime does not make it root's (gate site-up 2026-12-20:
	// the first start could not write ~/statbus).
	inits, _ := pod["initContainers"].([]any)
	// The first makes the checkout; the next (5amxt1) puts the checkout's
	// tracked files back onto the volumes mounted inside it.
	if len(inits) < 1 {
		t.Fatalf("upgrader init containers %v, want the one that makes the checkout first", inits)
	}
	init := inits[0].(map[string]any)
	if cmd := strings.Join(toStrings(init["command"]), " "); cmd != "mkdir -p /home/statbus/statbus" {
		t.Fatalf("init command %q, want mkdir -p /home/statbus/statbus", cmd)
	}
	if _, root := init["securityContext"]; root {
		t.Fatalf("the init container runs as the image's user, statbus: %v", init["securityContext"])
	}
	im := init["volumeMounts"].([]any)
	if len(im) != 1 || volClaim[im[0].(map[string]any)["name"].(string)] != "upgrader-home" || im[0].(map[string]any)["mountPath"] != "/home/statbus" {
		t.Fatalf("init mounts %v, want upgrader-home at /home/statbus only", im)
	}
	// kubectl exec deploy/statbus-upgrader reaches the upgrader, as ssh
	// reaches a server's host, with nothing said about the init container
	// (gate happy-upgrade 2026-12-20 read kubectl's "Defaulted container").
	meta := upgrader["spec"].(map[string]any)["template"].(map[string]any)["metadata"].(map[string]any)
	if a, _ := meta["annotations"].(map[string]any); a["kubectl.kubernetes.io/default-container"] != "statbus-upgrader" {
		t.Fatalf("upgrader pod annotations %v, want kubectl.kubernetes.io/default-container: statbus-upgrader", a)
	}
}

func toStrings(v any) []string {
	var out []string
	for _, s := range v.([]any) {
		out = append(out, s.(string))
	}
	return out
}
