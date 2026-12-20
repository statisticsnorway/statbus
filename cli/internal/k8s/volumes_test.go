package k8s

import (
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/dbdump"
)

// The health reading measures each StatBus volume the upgrader pod mounts
// by its own fill (p9j6fy), at the paths the chart mounts them, named as
// their claims.
func TestHealthReadingMeasuresEachMountedVolume(t *testing.T) {
	g := &GitRuntime{Upgrade: &Upgrade{ProjDir: "/home/statbus/statbus", Home: "/home/statbus", DataDir: "/var/lib/postgresql/data"}}
	var vols []string
	for _, v := range g.Volumes() {
		vols = append(vols, v.Name+"="+v.Path)
	}
	want := "upgrader-home=/home/statbus db-data=/var/lib/postgresql/data db-snapshots=/home/statbus/statbus-upgrade-snapshots db-backups=" + dbdump.DumpsDir("/home/statbus/statbus") + " maintenance=/home/statbus/statbus/maintenance"
	if got := strings.Join(vols, " "); got != want {
		t.Fatalf("Volumes = %s\nwant      %s", got, want)
	}
}
