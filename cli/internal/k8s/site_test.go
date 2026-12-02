package k8s

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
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
