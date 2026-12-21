package cmd

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// The pod's runtime works in the Service's project directory, whatever
// directory the operator runs ./sb from.
func TestK8sRuntimeUsesTheServicesProjDir(t *testing.T) {
	projDir := t.TempDir()
	sub := filepath.Join(projDir, "migrations")
	if err := os.Mkdir(sub, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Chdir(sub)
	t.Setenv(platform.PodVariable, platform.PodValue)
	t.Setenv("STATBUS_SITE_REPO", "ssh://git@example.org/site.git")
	saved := kubeInCluster
	kubeInCluster = func() (*k8s.Kube, error) { return &k8s.Kube{}, nil }
	t.Cleanup(func() { kubeInCluster = saved })

	u, err := useKubernetesRuntime(upgrade.NewService(projDir, false, "test", "test"))
	if err != nil {
		t.Fatal(err)
	}
	if u.ProjDir != projDir {
		t.Fatalf("runtime ProjDir = %q, want the Service's %q", u.ProjDir, projDir)
	}
}
