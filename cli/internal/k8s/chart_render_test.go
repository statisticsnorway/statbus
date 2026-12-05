package k8s

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Flux renders the chart with the site's values files only (the
// HelmRelease's valuesFiles replace the chart's values.yaml), so every value
// the pods need has its default in the templates. The upgrader pod reads
// the registry with statbus-sb:<commit> from STATBUS_REGISTRY; the flux box
// walk of 2026-12-05 rendered it empty and the first start stopped there.
func TestChartRendersTheUpgraderRegistryWithoutTheChartValues(t *testing.T) {
	if _, err := exec.LookPath("helm"); err != nil {
		t.Skip("helm is not installed")
	}
	chart := filepath.Join(t.TempDir(), "statbus")
	if out, err := exec.Command("cp", "-R", "../../../helm/statbus", chart).CombinedOutput(); err != nil {
		t.Fatalf("copy the chart: %v %s", err, out)
	}
	if err := os.Remove(filepath.Join(chart, "values.yaml")); err != nil {
		t.Fatal(err)
	}
	site := filepath.Join(t.TempDir(), "values-site.yaml")
	if err := os.WriteFile(site, []byte(`commitShort: "aaaa1111"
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
