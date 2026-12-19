package cmd

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/installinput"
)

// A Kubernetes site's settings take the unattended answers as a server's
// do: the release signer named in the answer file (TRUST_GITHUB_USER) is
// the one the Trusted signers step trusts, with no --trust-github-user.
func TestK8sSettingsTakeTheAnswerFilesSigner(t *testing.T) {
	dir, content := unattendedFixture(t)
	input := filepath.Join(t.TempDir(), "input.env")
	if err := os.WriteFile(input, []byte(content+"TRUST_GITHUB_USER=jhf\n"), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv(installinput.EnvConfig, input)
	trusted := ""
	steps := k8sSettingsSteps
	t.Cleanup(func() { k8sSettingsSteps = steps })
	k8sSettingsSteps = k8sSettingsSteps[:0:0]
	for _, st := range steps {
		if st.name == "Trusted signers" {
			st.done = func(string) bool { return false }
			st.run = func(string) error { trusted = trustGitHubUser; return nil }
			k8sSettingsSteps = append(k8sSettingsSteps, st)
		}
	}
	if err := makeK8sSettings(dir); err != nil {
		t.Fatal(err)
	}
	if trusted != "jhf" {
		t.Fatalf("the Trusted signers step saw signer %q, want the answer file's jhf", trusted)
	}
}

// readK8sSite takes the workstation's inputs from the environment, with
// the defaults the guide names, and names every missing input at once.
func TestReadK8sSiteDefaultsAndMissingInputs(t *testing.T) {
	env := map[string]string{
		"STATBUS_SITE_REPO_URL":    "ssh://git@host/site.git",
		"STATBUS_SITE_DEPLOY_KEY":  "/k/id",
		"STATBUS_SITE_KNOWN_HOSTS": "/k/known_hosts",
		"STATBUS_GITOPS":           "flux",
		"SOPS_AGE_KEY_FILE":        "/k/age.key",
		"SOPS_AGE_RECIPIENTS":      "age1xyz",
	}
	s, err := readK8sSite("/w/statbus", func(k string) string { return env[k] })
	if err != nil {
		t.Fatal(err)
	}
	want := k8sSite{RepoURL: "ssh://git@host/site.git", DeployKey: "/k/id", KnownHosts: "/k/known_hosts",
		PushURL: "ssh://git@host/site.git", RepoDir: "/w/statbus-repo", Age: "age1xyz", GitOps: "flux", Namespace: "statbus"}
	if s != want {
		t.Fatalf("readK8sSite = %+v, want %+v", s, want)
	}

	_, err = readK8sSite(t.TempDir(), func(k string) string {
		if k == "STATBUS_GITOPS" {
			return "flux"
		}
		return ""
	})
	wantErr := "sb install --k8s needs, in the environment:\n" +
		"  STATBUS_SITE_REPO_URL (the site repository's ssh URL, as the cluster reaches it)\n" +
		"  STATBUS_SITE_DEPLOY_KEY (a private key file with write access to it)\n" +
		"  STATBUS_SITE_KNOWN_HOSTS (a known_hosts file with its host's key)\n" +
		"  SOPS_AGE_KEY_FILE (the age key that decrypts the site's Secrets)\n" +
		"  SOPS_AGE_RECIPIENTS (the age public key the Secrets are sealed for; a new site repository has none yet)\n" +
		"(doc/kubernetes-install.md, Install)"
	if err == nil || err.Error() != wantErr {
		t.Fatalf("readK8sSite with one input: %v\nwant %s", err, wantErr)
	}

	env["STATBUS_GITOPS"] = "jenkins"
	if _, err := readK8sSite("/w/statbus", func(k string) string { return env[k] }); err == nil || !strings.HasPrefix(err.Error(), "STATBUS_GITOPS: ") {
		t.Fatalf("readK8sSite with STATBUS_GITOPS=jenkins: %v", err)
	}
}

// writeSiteValues keeps the values it does not own (sealed ones, a
// site's own additions) and rewrites the ones from the workstation's
// inputs, so a rerun follows a changed input.
func TestWriteSiteValuesFollowsTheInputs(t *testing.T) {
	repo := t.TempDir()
	path := filepath.Join(repo, "values-site.yaml")
	before := "# The site's chart values.\n" +
		"commitShort: \"abcd1234\"\n" +
		"upgrader:\n  repo: \"ssh://old\"\n  gitops: \"argocd\"\n  siteURL: \"https://old\"\n" +
		"registry: \"old.example/statbus\"\n" +
		"dockerHubRegistry: \"old.example/hub\"\n" +
		"imagePullSecrets: [statbus-registry]\n" +
		"registryCA: statbus-registry-ca\n" +
		"appArmorProfiles: {db: Unconfined}\n"
	if err := os.WriteFile(path, []byte(before), 0o644); err != nil {
		t.Fatal(err)
	}
	s := k8sSite{RepoURL: "ssh://new", GitOps: "flux", Registry: "zot.example/statbus", DockerHubRegistry: "zot.example/hub"}
	if err := writeSiteValues(repo, s, "https://site.example"); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(path)
	want := "# The site's chart values.\n" +
		"commitShort: \"abcd1234\"\n" +
		"appArmorProfiles: {db: Unconfined}\n" +
		"upgrader:\n  repo: \"ssh://new\"\n  gitops: \"flux\"\n  siteURL: \"https://site.example\"\n" +
		"registry: \"zot.example/statbus\"\n" +
		"dockerHubRegistry: \"zot.example/hub\"\n" +
		"imagePullSecrets: [statbus-registry]\n"
	if string(got) != want {
		t.Fatalf("values-site.yaml =\n%s\nwant\n%s", got, want)
	}

	// Without a mirror the registry values go: images come from ghcr.io.
	if err := writeSiteValues(repo, k8sSite{RepoURL: "ssh://new", GitOps: "flux"}, "https://site.example"); err != nil {
		t.Fatal(err)
	}
	got, _ = os.ReadFile(path)
	want = "# The site's chart values.\n" +
		"commitShort: \"abcd1234\"\n" +
		"appArmorProfiles: {db: Unconfined}\n" +
		"upgrader:\n  repo: \"ssh://new\"\n  gitops: \"flux\"\n  siteURL: \"https://site.example\"\n"
	if string(got) != want {
		t.Fatalf("values-site.yaml without a mirror =\n%s\nwant\n%s", got, want)
	}
}

// The workstation install ends when the pod has the version checked out,
// its upgrader enabled and nothing holding the checkout.
func TestPodInstalledJudgesTheProbe(t *testing.T) {
	for _, c := range []struct {
		probe string
		done  bool
		why   string
	}{
		{"abcd1234\nenabled\nfree\n", true, ""},
		{"", false, "the statbus-upgrader pod is not ready yet"},
		{"none\nnot-enabled\nfree", false, "the pod has not checked out StatBus yet"},
		{"ffff0000\nenabled\nfree", false, "the pod's checkout is at ffff0000"},
		{"abcd1234\nnot-enabled\nheld", false, "an install or upgrade is running in the pod"},
		{"abcd1234\nnot-enabled\nfree", false, "the pod's install has not finished"},
	} {
		done, why := podInstalled(c.probe, "abcd1234")
		if done != c.done || why != c.why {
			t.Errorf("podInstalled(%q) = %v %q, want %v %q", c.probe, done, why, c.done, c.why)
		}
	}
}

func TestCommitShortOf(t *testing.T) {
	if v := commitShortOf("# x\ncommitShort: \"abcd1234\"\nupgraderDigest: \"sha256:1\"\n"); v != "abcd1234" {
		t.Fatalf("commitShortOf = %q", v)
	}
	if v := commitShortOf("upgrader:\n  repo: x\n"); v != "" {
		t.Fatalf("commitShortOf without one = %q", v)
	}
}

// Argo CD's repository Secret is applied as the cluster stores it: the
// values in data, base64-encoded, so applying it again to a site that
// holds it reports "unchanged" and kubectl's last-applied record matches
// the object.
func TestArgoRepositorySecretIsTheStoredObject(t *testing.T) {
	got, err := argoRepositorySecret("ssh://git@git.example:22/site", []byte("KEY\n"))
	if err != nil {
		t.Fatal(err)
	}
	var obj map[string]any
	if err := json.Unmarshal(got, &obj); err != nil {
		t.Fatal(err)
	}
	b64 := func(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }
	want := map[string]any{
		"apiVersion": "v1",
		"kind":       "Secret",
		"metadata": map[string]any{
			"name":      "repo-statbus-site",
			"namespace": "argocd",
			"labels":    map[string]any{"argocd.argoproj.io/secret-type": "repository"},
		},
		"data": map[string]any{
			"type":          b64("git"),
			"url":           b64("ssh://git@git.example:22/site"),
			"sshPrivateKey": b64("KEY\n"),
		},
	}
	if !reflect.DeepEqual(obj, want) {
		t.Errorf("repository Secret:\n got %v\nwant %v", obj, want)
	}
}
