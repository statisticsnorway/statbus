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

// The egress proxy allows the host the site fetches StatBus from: GitHub
// when upgrader.statbusRepository is on github.com, else the site's own
// mirror when it is outside the cluster, and nothing for an in-cluster one,
// which the upgrader reaches directly. A site with its own mirror reaches
// nothing on github.com (task cdmzy6).
func TestEgressAllowlistFollowsTheStatbusRepository(t *testing.T) {
	_, helmErr := exec.LookPath("helm")
	needTool(t, helmErr == nil, "helm is not installed")
	for _, c := range []struct{ repository, want string }{
		{"", "^api\\.github\\.com:443$\n^github\\.com:443$\n^codeload\\.github\\.com:443$\n^([a-z0-9-]+\\.)*statbus\\.org:443$"},
		{"https://github.com/statisticsnorway/statbus.git", "^api\\.github\\.com:443$\n^github\\.com:443$\n^codeload\\.github\\.com:443$\n^([a-z0-9-]+\\.)*statbus\\.org:443$"},
		{"https://git.example.org/mirrors/statbus.git", "^git\\.example\\.org:443$\n^([a-z0-9-]+\\.)*statbus\\.org:443$"},
		{"git@git.example.org:mirrors/statbus.git", "^git\\.example\\.org:443$\n^([a-z0-9-]+\\.)*statbus\\.org:443$"},
		{"http://soft-serve.git.svc.cluster.local:23232/statbus.git", "^([a-z0-9-]+\\.)*statbus\\.org:443$"},
	} {
		t.Run(c.repository, func(t *testing.T) {
			repo := ""
			if c.repository != "" {
				repo = "\n  statbusRepository: \"" + c.repository + "\""
			}
			site := filepath.Join(t.TempDir(), "values-site.yaml")
			if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
upgraderDigest: "sha256:`+strings.Repeat("c", 64)+`"
postgrestImage: "postgrest/postgrest:v16.6"
egressProxy:
  enabled: true
  upgraderEgress: [{to: [{ipBlock: {cidr: 10.0.0.1/32}}], ports: [{protocol: TCP, port: 6443}]}]
upgrader:
  repo: "ssh://git.example.org/site.git"
  siteURL: "https://statbus.example.org"`+repo+"\n"), 0o644); err != nil {
				t.Fatal(err)
			}
			out, err := exec.Command("helm", "template", "statbus", "../../../helm/statbus", "-f", site).CombinedOutput()
			if err != nil {
				t.Fatalf("helm template: %v\n%s", err, out)
			}
			dec := yaml.NewDecoder(bytes.NewReader(out))
			for {
				var doc struct {
					Kind     string
					Metadata struct{ Name string }
					Data     map[string]string
				}
				if err := dec.Decode(&doc); err == io.EOF {
					break
				} else if err != nil {
					t.Fatal(err)
				}
				if doc.Kind == "ConfigMap" && doc.Metadata.Name == "egress-filter" {
					if got := strings.TrimSpace(doc.Data["filter"]); got != c.want {
						t.Fatalf("egress allowlist:\n%s\nwant:\n%s", got, c.want)
					}
					return
				}
			}
			t.Fatalf("no egress-filter ConfigMap:\n%s", out)
		})
	}
}
