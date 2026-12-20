package k8s

import (
	"bytes"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

// Kubernetes mirrors the server's one maintenance folder (404pxw, 5amxt1):
// claim maintenance, mounted read-write by the upgrader at the checkout's
// maintenance/ (where it writes the marker, the live log, logs and the
// health reading) and read-only by the proxy at /statbus-maintenance, the
// path the Caddyfile reads, on the db's node with the upgrader. No
// ConfigMap statbus-maintenance switches it any more.
func TestChartMountsTheMaintenanceFolderAsItsOwnVolume(t *testing.T) {
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	site := filepath.Join(t.TempDir(), "values-site.yaml")
	if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
postgrestImage: "postgrest/postgrest:v16.6"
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
	type mount struct {
		Name      string `yaml:"name"`
		MountPath string `yaml:"mountPath"`
		ReadOnly  bool   `yaml:"readOnly"`
	}
	type volume struct {
		Name string `yaml:"name"`
		PVC  *struct {
			ClaimName string `yaml:"claimName"`
		} `yaml:"persistentVolumeClaim"`
	}
	type doc struct {
		Kind     string
		Metadata struct{ Name string }
		Spec     struct {
			Template struct {
				Spec struct {
					Affinity   map[string]any `yaml:"affinity"`
					Containers []struct {
						Name         string  `yaml:"name"`
						VolumeMounts []mount `yaml:"volumeMounts"`
					} `yaml:"containers"`
					Volumes []volume `yaml:"volumes"`
				} `yaml:"spec"`
			} `yaml:"template"`
		} `yaml:"spec"`
	}
	claims := map[string]bool{}
	pods := map[string]doc{}
	dec := yaml.NewDecoder(bytes.NewReader(out))
	for {
		var d doc
		if err := dec.Decode(&d); err == io.EOF {
			break
		} else if err != nil {
			t.Fatal(err)
		}
		switch d.Kind {
		case "PersistentVolumeClaim":
			claims[d.Metadata.Name] = true
		case "ConfigMap":
			if d.Metadata.Name == "statbus-maintenance" {
				t.Errorf("the chart renders ConfigMap statbus-maintenance; the marker is a file in the maintenance volume")
			}
		case "Deployment":
			pods[d.Metadata.Name] = d
		}
	}
	if !claims["maintenance"] {
		t.Fatalf("no claim maintenance; claims %v", claims)
	}
	// mountOf: the mount of claim maintenance in deployment name's first container.
	mountOf := func(name string) (mount, bool) {
		spec := pods[name].Spec.Template.Spec
		vol := ""
		for _, v := range spec.Volumes {
			if v.PVC != nil && v.PVC.ClaimName == "maintenance" {
				vol = v.Name
			}
		}
		for _, m := range spec.Containers[0].VolumeMounts {
			if vol != "" && m.Name == vol {
				return m, true
			}
		}
		return mount{}, false
	}
	if m, ok := mountOf("statbus-upgrader"); !ok || m.MountPath != "/home/statbus/statbus/maintenance" || m.ReadOnly {
		t.Errorf("upgrader mounts maintenance as %+v (found %v), want read-write at /home/statbus/statbus/maintenance", m, ok)
	}
	if m, ok := mountOf("proxy"); !ok || m.MountPath != "/statbus-maintenance" || !m.ReadOnly {
		t.Errorf("proxy mounts maintenance as %+v (found %v), want read-only at /statbus-maintenance", m, ok)
	}
	if pods["proxy"].Spec.Template.Spec.Affinity == nil {
		t.Errorf("the proxy has no affinity: a ReadWriteOnce maintenance volume needs it on the upgrader's node")
	}
}
