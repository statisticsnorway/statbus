package k8s

import (
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

func clusterInput(gitops string) ClusterInput {
	return ClusterInput{
		GitOps:      gitops,
		Namespace:   "statbus",
		RepoURL:     "ssh://git.example.org/site.git",
		DeployKey:   []byte("-----BEGIN OPENSSH PRIVATE KEY-----\nk\n-----END OPENSSH PRIVATE KEY-----\n"),
		KnownHosts:  "git.example.org ssh-ed25519 AAAAnew\n",
		SyncTimeout: 3600,
	}
}

func refs(steps []ClusterStep) []string {
	var r []string
	for _, s := range steps {
		r = append(r, s.Ref())
	}
	return r
}

// The plan lists every object the cluster team applies, per GitOps tool.
func TestClusterPlanListsEveryObjectPerTool(t *testing.T) {
	argo, err := ClusterPlan(clusterInput("argocd"))
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"Namespace statbus",
		"ConfigMap statbus/statbus-cluster",
		"ServiceAccount statbus/statbus-site-admin",
		"RoleBinding statbus/statbus-site-admin",
		"Secret argocd/repo-statbus-site",
		"ConfigMap argocd/argocd-ssh-known-hosts-cm",
		"ConfigMap argocd/argocd-cmd-params-cm",
		"Application argocd/statbus",
		"Role argocd/statbus-upgrader-app",
		"RoleBinding argocd/statbus-upgrader-app",
	}
	if got := refs(argo); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("argocd plan:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	flux, err := ClusterPlan(clusterInput("flux"))
	if err != nil {
		t.Fatal(err)
	}
	want = []string{
		"Namespace statbus",
		"ConfigMap statbus/statbus-cluster",
		"ServiceAccount statbus/statbus-site-admin",
		"RoleBinding statbus/statbus-site-admin",
		"Secret flux-system/statbus-site-git",
		"GitRepository flux-system/statbus-site",
		"HelmRelease flux-system/statbus",
		"Role flux-system/statbus-upgrader-flux",
		"RoleBinding flux-system/statbus-upgrader-flux",
	}
	if got := refs(flux); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Fatalf("flux plan:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	for _, s := range flux {
		if s.Kind != "HelmRelease" {
			continue
		}
		type step struct {
			DisableWait bool `yaml:"disableWait"`
		}
		var release struct {
			Spec struct{ Install, Upgrade step }
		}
		if err := yaml.Unmarshal(s.Manifest, &release); err != nil {
			t.Fatal(err)
		}
		if !release.Spec.Install.DisableWait || !release.Spec.Upgrade.DisableWait {
			t.Fatalf("Flux must take the next commit while a workload is unready:\n%s", s.Manifest)
		}
	}
	in := clusterInput("flux")
	in.PostgresEntrypoint = true
	withPG, _ := ClusterPlan(in)
	if last := withPG[len(withPG)-1].Ref(); last != "HelmChartConfig kube-system/traefik" {
		t.Fatalf("with the postgres entrypoint the plan ends with %q", last)
	}
	if _, err := ClusterPlan(clusterInput("rancher")); err == nil {
		t.Fatal("an unknown GitOps tool must be refused")
	}
	// The StatBus administrator reads the cluster team's choices in the
	// site's namespace (ClusterInfo).
	in = clusterInput("argocd")
	in.FrontAddresses = "203.0.113.10"
	steps, _ := ClusterPlan(in)
	if m := string(steps[1].Manifest); !strings.Contains(m, `gitops: "argocd"`) || !strings.Contains(m, `traefikAddresses: "203.0.113.10"`) {
		t.Fatalf("ClusterInfo:\n%s", m)
	}
}

// Argo CD's known hosts keep the lines already there; the sync timeout
// restarts the controller only when it changes.
func TestClusterPlanArgoMergesKnownHostsAndTimeout(t *testing.T) {
	in := clusterInput("argocd")
	in.ArgoKnownHosts = "github.com ssh-ed25519 AAAAgh\n"
	steps, _ := ClusterPlan(in)
	byRef := map[string]ClusterStep{}
	for _, s := range steps {
		byRef[s.Ref()] = s
	}
	kh := string(byRef["ConfigMap argocd/argocd-ssh-known-hosts-cm"].Manifest)
	for _, l := range []string{"github.com ssh-ed25519 AAAAgh", "git.example.org ssh-ed25519 AAAAnew"} {
		if !strings.Contains(kh, l) {
			t.Fatalf("known hosts lacks %q:\n%s", l, kh)
		}
	}
	to := byRef["ConfigMap argocd/argocd-cmd-params-cm"]
	if !strings.Contains(string(to.Manifest), `controller.sync.timeout.seconds: "3600"`) || to.Restart == "" {
		t.Fatalf("sync timeout step: %+v", to)
	}
	in.ArgoSyncTimeout = "3600"
	steps, _ = ClusterPlan(in)
	for _, s := range steps {
		if s.Ref() == "ConfigMap argocd/argocd-cmd-params-cm" {
			t.Fatal("a sync timeout already set needs no step")
		}
	}
}

// The YAML-only mode writes exactly what apply creates: one file per step,
// holding the step's manifest.
func TestWriteClusterYAMLIsWhatApplyCreates(t *testing.T) {
	for _, tool := range []string{"argocd", "flux"} {
		steps, _ := ClusterPlan(clusterInput(tool))
		dir := t.TempDir()
		if err := WriteClusterYAML(dir, steps); err != nil {
			t.Fatal(err)
		}
		entries, _ := os.ReadDir(dir)
		var names []string
		for _, e := range entries {
			if strings.HasSuffix(e.Name(), ".yaml") {
				names = append(names, e.Name())
			}
		}
		sort.Strings(names)
		if len(names) != len(steps) {
			t.Fatalf("%s: %d files for %d steps: %v", tool, len(names), len(steps), names)
		}
		for i, s := range steps {
			b, err := os.ReadFile(filepath.Join(dir, names[i]))
			if err != nil {
				t.Fatal(err)
			}
			if !strings.HasSuffix(string(b), string(s.Manifest)) {
				t.Fatalf("%s %s: file is not the applied manifest:\n%s", tool, names[i], b)
			}
		}
		if _, err := os.Stat(filepath.Join(dir, "README.txt")); err != nil {
			t.Fatalf("%s: no README.txt saying what to run after: %v", tool, err)
		}
	}
}

// Each check names what is missing.
func TestMissingObjectsNamesEach(t *testing.T) {
	steps, _ := ClusterPlan(clusterInput("flux"))
	have := map[string]bool{"Namespace statbus": true, "HelmRelease flux-system/statbus": true}
	missing := MissingObjects(steps, func(s ClusterStep) (bool, error) { return have[s.Ref()], nil })
	if len(missing) != len(steps)-2 {
		t.Fatalf("missing %v", missing)
	}
	for _, m := range missing {
		if m == "Namespace statbus" || m == "HelmRelease flux-system/statbus" {
			t.Fatalf("%s is present but named missing", m)
		}
	}
	if !contains(missing, "Secret flux-system/statbus-site-git") {
		t.Fatalf("missing list does not name the repository credentials: %v", missing)
	}
}

func contains(l []string, s string) bool {
	for _, x := range l {
		if x == s {
			return true
		}
	}
	return false
}

func TestJudgeStorage(t *testing.T) {
	for _, c := range []struct {
		out             string
		share, enforces bool
		fault           bool
	}{
		// The volume's own file system is the claim's size: enforced.
		{"writer: df-kib 1015808\nreader: shared\n", true, true, false},
		// It shows the node's disk: sizes are not enforced.
		{"writer: df-kib 157286400\nreader: shared\n", true, false, false},
		{"writer: df-kib 1015808\nreader: not-shared\n", false, true, true},
		{"writer: df-kib 1015808\n", false, true, true},
	} {
		r := JudgeStorage("local-path", c.out, 1048576)
		if r.Shares != c.share || r.EnforcesSize != c.enforces || (r.Fault != "") != c.fault {
			t.Fatalf("%q: %+v", c.out, r)
		}
		if c.fault && !strings.Contains(r.Fault, "local-path") {
			t.Fatalf("fault must name the class: %q", r.Fault)
		}
	}
}

func TestJudgeSignal(t *testing.T) {
	if f := JudgeSignal("signal-ok\n"); f != "" {
		t.Fatalf("ok judged %q", f)
	}
	for _, out := range []string{"signal-denied\n", ""} {
		if f := JudgeSignal(out); !strings.Contains(f, "AppArmor") || !strings.Contains(f, "k3s v1.37.4+k3s1") {
			t.Fatalf("%q judged %q", out, f)
		}
	}
}

func TestJudgeSyncTimeout(t *testing.T) {
	if f := JudgeSyncTimeout("3600"); f != "" {
		t.Fatal(f)
	}
	for _, v := range []string{"", "0"} {
		if f := JudgeSyncTimeout(v); !strings.Contains(f, ArgoSyncTimeoutKey) {
			t.Fatalf("%q judged %q", v, f)
		}
	}
}

// install.sh --k8s names the class and the setting when the upgrader cannot
// mount the db's volumes.
func TestVolumeShareFault(t *testing.T) {
	ev := "Warning  FailedAttachVolume  pod/statbus-upgrader-x  Multi-Attach error for volume \"pvc-1\" Volume is already used by pod(s) statbus-db-0"
	f := VolumeShareFault(ev, "longhorn")
	if !strings.Contains(f, "longhorn") || !strings.Contains(f, "db.storageClass") {
		t.Fatalf("fault %q", f)
	}
	// Hetzner CSI on one node: the db's read-only mount of upgrader-home
	// beside the upgrader's read-write one.
	busy := "FailedMount db-0 MountVolume.SetUp failed for volume \"pvc-2\" : rpc error: code = Internal desc = failed to publish volume: mount failed: exit status 255 ... mount: mounting /dev/sdb on /var/lib/kubelet/pods/x/mount failed: Resource busy"
	if f := VolumeShareFault(busy, "hcloud-volumes"); !strings.Contains(f, "hcloud-volumes") || !strings.Contains(f, "db.storageClass") {
		t.Fatalf("Resource busy fault %q", f)
	}
	if VolumeShareFault("Normal Scheduled pod/statbus-upgrader-x", "longhorn") != "" {
		t.Fatal("no attach error, no fault")
	}
}

func TestSendBackChecklistFillsEveryLine(t *testing.T) {
	c := SendBack{
		GitOps: "argocd", Namespace: "statbus", Kubeconfig: "statbus-admin.kubeconfig",
		SyncTimeout: "3600", APIAddresses: "10.0.0.1 6443", PostgresEntrypoint: false,
		StorageClass: "local-path", Storage: StorageResult{Shares: true, EnforcesSize: false},
		SignalFault: "", Missing: nil,
	}
	md := c.Markdown()
	for _, want := range []string{"statbus-admin.kubeconfig", "3600", "10.0.0.1 6443", "local-path", "not needed", "AppArmor signal denials | no", "enforces sizes | no"} {
		if !strings.Contains(md, want) {
			t.Fatalf("checklist lacks %q:\n%s", want, md)
		}
	}
}
