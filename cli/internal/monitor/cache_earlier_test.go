package monitor

import (
	"os"
	"path/filepath"
	"testing"
)

// While ~/statbus-maintenance exists, a Caddy with the earlier release's
// mounts reads /monitor from it (maintenance.EarlierFolder), so the reading is
// written there too; once it is removed, only the maintenance folder gets it.
func TestWriteReadingReachesTheEarlierFolder(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	projDir := t.TempDir()
	earlier := filepath.Join(home, "statbus-maintenance")
	if err := os.MkdirAll(earlier, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := WriteReading(projDir, Reading{Status: StatusCritical}); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{filepath.Join(projDir, "maintenance"), earlier} {
		for _, name := range []string{"monitor.json", "monitor.critical"} {
			if _, err := os.Stat(filepath.Join(dir, name)); err != nil {
				t.Fatalf("%s not written in %s: %v", name, dir, err)
			}
		}
	}
	if err := os.RemoveAll(earlier); err != nil {
		t.Fatal(err)
	}
	if err := WriteReading(projDir, Reading{Status: StatusOK}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(earlier); !os.IsNotExist(err) {
		t.Fatalf("writing recreated the earlier folder: %v", err)
	}
}
