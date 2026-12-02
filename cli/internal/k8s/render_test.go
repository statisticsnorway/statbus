package k8s

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/project"
)

// The cluster gets exactly the environment Docker Compose gives each
// container: the Compose loader in sb and `docker compose config` resolve
// the same files to the same maps.
func TestServiceEnvironmentsEqualDockerComposeConfig(t *testing.T) {
	projDir := project.Dir()
	if _, err := os.Stat(filepath.Join(projDir, ".env")); err != nil {
		t.Skip("no generated .env in the checkout (run ./sb config generate)")
	}
	if _, err := exec.LookPath("docker"); err != nil {
		t.Skip("docker not installed")
	}
	cmd := exec.Command("docker", "compose", "--profile", "all", "config", "--format", "json")
	cmd.Dir = projDir
	out, err := cmd.Output()
	if err != nil {
		t.Fatalf("docker compose config: %v", err)
	}
	var compose struct {
		Services map[string]struct {
			Environment map[string]*string `json:"environment"`
		} `json:"services"`
	}
	if err := json.Unmarshal(out, &compose); err != nil {
		t.Fatal(err)
	}
	got, err := ServiceEnvironments(context.Background(), projDir)
	if err != nil {
		t.Fatal(err)
	}
	for _, svc := range Services {
		want := map[string]string{}
		for k, v := range compose.Services[svc].Environment {
			if v != nil {
				want[k] = *v
			}
		}
		if len(want) == 0 {
			t.Fatalf("%s: docker compose config gave no environment", svc)
		}
		if !reflect.DeepEqual(got[svc], want) {
			t.Errorf("%s environment differs from docker compose config:\n got %v\nwant %v", svc, got[svc], want)
		}
	}
}

// A certificate placed by `sb cert install` (caddy/data/custom-certs) is
// carried as Secret statbus-custom-certs, never as a ConfigMap, so the key
// is sealed with the other credentials.
func TestRenderCarriesProvidedCertificateAsSecret(t *testing.T) {
	projDir := project.Dir()
	if _, err := os.Stat(filepath.Join(projDir, ".env")); err != nil {
		t.Skip("no generated .env in the checkout (run ./sb config generate)")
	}
	certDir := filepath.Join(projDir, "caddy", "data", "custom-certs")
	if _, err := os.Stat(certDir); err == nil {
		t.Skip("checkout already holds custom certs; not touching them")
	}
	if err := os.MkdirAll(certDir, 0700); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(certDir) })
	for name, content := range map[string]string{"cert.crt": "CERT", "cert.key": "KEY"} {
		if err := os.WriteFile(filepath.Join(certDir, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	objs, err := Render(context.Background(), projDir, "statbus")
	if err != nil {
		t.Fatal(err)
	}
	for _, o := range objs {
		m := o.Manifest["metadata"].(map[string]any)
		if m["name"] != "statbus-custom-certs" {
			continue
		}
		if !o.Secret || o.Manifest["kind"] != "Secret" {
			t.Fatalf("custom certs rendered as %v, secret=%v", o.Manifest["kind"], o.Secret)
		}
		data := o.Manifest["data"].(map[string]any)
		if data["cert.key"] != "S0VZ" || data["cert.crt"] != "Q0VSVA==" {
			t.Fatalf("data %v", data)
		}
		return
	}
	t.Fatal("no statbus-custom-certs object")
}
