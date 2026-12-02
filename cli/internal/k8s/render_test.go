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
