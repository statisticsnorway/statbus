package k8s

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// A sealed site repository holds no plaintext secret value, decrypts back to
// exactly the rendered objects, and re-sealing an unchanged Secret leaves
// its ciphertext byte for byte (no Git change).
func TestSealUnsealRoundTrip(t *testing.T) {
	for _, bin := range []string{"sops", "age-keygen"} {
		if _, err := exec.LookPath(bin); err != nil {
			t.Skip(bin + " not installed")
		}
	}
	dir := t.TempDir()
	keyFile := filepath.Join(dir, "age.key")
	if out, err := exec.Command("age-keygen", "-o", keyFile).CombinedOutput(); err != nil {
		t.Fatalf("age-keygen: %v %s", err, out)
	}
	pub, err := exec.Command("age-keygen", "-y", keyFile).Output()
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("SOPS_AGE_KEY_FILE", keyFile)
	repo := filepath.Join(dir, "repo")
	objs := []Object{
		{Name: "env-db.json", Manifest: secret("statbus", "statbus-env-db", map[string]string{"POSTGRES_ADMIN_PASSWORD": "s3cret-value"}), Secret: true},
		{Name: "caddy-config.json", Manifest: configMap("statbus", "statbus-caddy-config", map[string]string{"Caddyfile": "import x"})},
	}
	recipient := strings.TrimSpace(string(pub))
	if err := Seal(repo, recipient, objs); err != nil {
		t.Fatal(err)
	}
	sealed, err := os.ReadFile(filepath.Join(repo, "objects", "env-db.sops.json"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(sealed), "czNjcmV0LXZhbHVl") || strings.Contains(string(sealed), "s3cret-value") {
		t.Fatal("sealed Secret contains the plaintext value")
	}
	got, err := Unseal(repo)
	if err != nil {
		t.Fatal(err)
	}
	names := map[string]map[string]any{}
	for _, m := range got {
		var o map[string]any
		if err := json.Unmarshal(m, &o); err != nil {
			t.Fatal(err)
		}
		names[o["metadata"].(map[string]any)["name"].(string)] = o
	}
	data := names["statbus-env-db"]["data"].(map[string]any)
	if data["POSTGRES_ADMIN_PASSWORD"] != "czNjcmV0LXZhbHVl" {
		t.Fatalf("decrypted value %v", data["POSTGRES_ADMIN_PASSWORD"])
	}
	if names["statbus-caddy-config"]["data"].(map[string]any)["Caddyfile"] != "import x" {
		t.Fatal("configmap not stored as is")
	}
	if r, err := SiteRecipient(repo); err != nil || r != recipient {
		t.Fatalf("recipient %q %v", r, err)
	}
	if err := Seal(repo, recipient, objs); err != nil {
		t.Fatal(err)
	}
	again, _ := os.ReadFile(filepath.Join(repo, "objects", "env-db.sops.json"))
	if string(again) != string(sealed) {
		t.Fatal("re-sealing an unchanged Secret changed its ciphertext")
	}
}

func TestSetCommitShortKeepsSiteLines(t *testing.T) {
	repo := t.TempDir()
	if err := os.WriteFile(filepath.Join(repo, ValuesFile), []byte("# mine\nproxy:\n  serviceType: ClusterIP\ncommitShort: \"aaaa1111\"\n"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := SetCommitShort(repo, "bbbb2222"); err != nil {
		t.Fatal(err)
	}
	data, _ := os.ReadFile(filepath.Join(repo, ValuesFile))
	if string(data) != "# mine\nproxy:\n  serviceType: ClusterIP\ncommitShort: \"bbbb2222\"\n" {
		t.Fatalf("values-site.yaml:\n%s", data)
	}
	if v, err := CommitShort(repo); err != nil || v != "bbbb2222" {
		t.Fatalf("%q %v", v, err)
	}
}

// A workstation's install on an existing site takes the site's files from
// the site repository, the sealed copy of the upgrader pod's checkout (the
// site's one home of its settings, skjn5m), not the workstation's older
// copies: afterwards the workstation renders exactly the pod's objects.
func TestTakeSiteFilesFromTheSiteRepository(t *testing.T) {
	dir := t.TempDir()
	keyFile, recipient := ageKey(t, dir)
	pod, ws, repo := filepath.Join(dir, "pod"), filepath.Join(dir, "ws"), filepath.Join(dir, "repo")
	checkoutAt(t, pod, "bbbb2222")
	checkoutAt(t, ws, "bbbb2222")
	for rel, content := range map[string]string{
		".env":                          "COMMIT_SHORT=bbbb2222\nNEW_SETTING=set-by-the-upgrade\n",
		".users.yml":                    "- email: a@example.org\n",
		"caddy/config/Caddyfile":        "# the upgrade's Caddyfile\n",
		"caddy/data/custom-certs/a.pem": "CERT\n",
		"caddy/data/custom-certs/a.key": "KEY\n",
		".env.credentials":              "POSTGRES_ADMIN_PASSWORD=changed-in-the-pod\n",
	} {
		if err := os.MkdirAll(filepath.Dir(filepath.Join(pod, rel)), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(pod, rel), []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	want, err := SiteFiles(pod, "statbus")
	if err != nil {
		t.Fatal(err)
	}

	// The site repository and the operator's local copy of it, which holds
	// an edit to values-site.yaml not yet committed (ops/k8s/site-up.sh
	// writes such lines before the install).
	bare := filepath.Join(dir, "site.git")
	gitIn(t, dir, "init", "-q", "--bare", "-b", "main", bare)
	gitIn(t, dir, "clone", "-q", bare, repo)
	if err := os.WriteFile(filepath.Join(repo, ValuesFile), []byte("commitShort: \"bbbb2222\"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	gitIn(t, repo, "add", "-A")
	gitIn(t, repo, "commit", "-q", "-m", "install")
	gitIn(t, repo, "push", "-q", "origin", "main")
	if err := os.WriteFile(filepath.Join(repo, ValuesFile), []byte("commitShort: \"bbbb2222\"\nappArmorProfiles: {}\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	// A new site: nothing sealed yet, the workstation's files stay.
	t.Setenv("SOPS_AGE_KEY_FILE", keyFile)
	if took, err := TakeSiteFiles(repo, "origin/main", ws); err != nil || took {
		t.Fatalf("TakeSiteFiles on a new site repository = %v, %v; want false, nil", took, err)
	}
	// The upgrader seals the pod's files and pushes; the local copy only
	// fetches.
	podRepo := filepath.Join(dir, "pod-repo")
	gitIn(t, dir, "clone", "-q", bare, podRepo)
	if err := Seal(podRepo, recipient, want); err != nil {
		t.Fatal(err)
	}
	gitIn(t, podRepo, "add", "-A")
	gitIn(t, podRepo, "commit", "-q", "-m", "upgrade")
	gitIn(t, podRepo, "push", "-q", "origin", "main")
	gitIn(t, repo, "fetch", "-q", "origin")
	if took, err := TakeSiteFiles(repo, "origin/main", ws); err != nil || !took {
		t.Fatalf("TakeSiteFiles = %v, %v; want true, nil", took, err)
	}
	if data, _ := os.ReadFile(filepath.Join(repo, ValuesFile)); !strings.Contains(string(data), "appArmorProfiles") {
		t.Fatalf("the local copy's uncommitted values-site.yaml edit is gone: %q", data)
	}
	got, err := SiteFiles(ws, "statbus")
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("the workstation's files after TakeSiteFiles render\n%v\nwant the site repository's\n%v", got, want)
	}
	if fi, err := os.Stat(filepath.Join(ws, ".env.credentials")); err != nil || fi.Mode().Perm() != 0o600 {
		t.Fatalf(".env.credentials mode %v %v, want 0600", fi.Mode().Perm(), err)
	}
}
