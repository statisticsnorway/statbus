package upgrade

import (
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
)

// devShSteps expands a dev.sh target into the commands it runs, following
// ./dev.sh sub-targets, from the target's case body up to its ';;'.
func devShSteps(t *testing.T, devSh, target string) []string {
	t.Helper()
	start := strings.Index(devSh, "\n    '"+target+"' )\n")
	if start < 0 {
		t.Fatalf("dev.sh has no target %q", target)
	}
	body := devSh[start+len("\n    '"+target+"' )\n"):]
	body = body[:strings.Index(body, "\n      ;;")]
	var steps []string
	for _, line := range strings.Split(body, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "echo ") {
			continue
		}
		if sub, ok := strings.CutPrefix(line, "./dev.sh "); ok && !strings.Contains(sub, " ") {
			steps = append(steps, devShSteps(t, devSh, sub)...)
			continue
		}
		steps = append(steps, line)
	}
	return steps
}

// mwrsva: --recreate recreates the database on the images the upgrade pulled.
// Its steps are exactly delete-db's followed by create-db's after the
// developer's image build, i.e. the same database creation with nothing built.
func TestRecreateRunsOnThePulledImages(t *testing.T) {
	_, thisFile, _, _ := runtime.Caller(0)
	src, err := os.ReadFile(filepath.Join(filepath.Dir(thisFile), "..", "..", "..", "dev.sh"))
	if err != nil {
		t.Fatal(err)
	}
	devSh := string(src)
	createDB := devShSteps(t, devSh, "create-db")
	if len(createDB) == 0 || createDB[0] != "./sb build all_except_app" {
		t.Fatalf("create-db no longer starts with the developer's image build: %v", createDB)
	}
	want := append(devShSteps(t, devSh, "delete-db"), createDB[1:]...)
	got := devShSteps(t, devSh, recreateDatabaseTarget)
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("./dev.sh %s runs\n  %s\nwant\n  %s", recreateDatabaseTarget,
			strings.Join(got, "\n  "), strings.Join(want, "\n  "))
	}
}
