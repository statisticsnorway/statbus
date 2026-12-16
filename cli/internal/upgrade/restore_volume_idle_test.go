package upgrade

import (
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// restoreDatabase writes the snapshot into the database volume only while
// postgres and its clients are stopped. The services were stopped before the
// rollback reached the restore, but a restore can wait a long time (a large
// snapshot, the harness stall), and `docker compose start app` in that time
// starts db with it. The 1395y7 walk (2026-12-16) saw the rsync run under that
// live postgres. The restore checks again right before it writes.
func TestRestoreDatabaseWritesTheVolumeOnlyWhileTheDatabaseIsStopped(t *testing.T) {
	tests := []struct {
		name      string
		dbState   string
		appState  string
		wantLive  []string
		wantWrite bool
	}{
		{name: "all stopped: the snapshot is written", dbState: "exited", appState: "exited", wantWrite: true},
		{name: "db and app started during the wait: held, nothing written", dbState: "running", appState: "running", wantLive: []string{"app (running)", "db (running)"}},
		{name: "db alone started: held, nothing written", dbState: "running", appState: "exited", wantLive: []string{"db (running)"}},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			projDir := t.TempDir()
			snapshot := t.TempDir()
			shimDir := t.TempDir()
			logPath := filepath.Join(shimDir, "docker.log")
			shim := `#!/bin/sh
printf '%s\n' "$*" >> "$STATBUS_TEST_DOCKER_LOG"
case "$*" in
	"compose ps -a --format json")
		printf '%s\n' '{"Service":"db","State":"'"$STATBUS_TEST_DB_STATE"'"}'
		printf '%s\n' '{"Service":"app","State":"'"$STATBUS_TEST_APP_STATE"'"}'
		printf '%s\n' '{"Service":"worker","State":"exited"}'
		printf '%s\n' '{"Service":"rest","State":"exited"}'
		printf '%s\n' '{"Service":"proxy","State":"running"}'
		;;
esac
exit 0
`
			if err := os.WriteFile(filepath.Join(shimDir, "docker"), []byte(shim), 0o755); err != nil {
				t.Fatal(err)
			}
			t.Setenv("PATH", shimDir+string(os.PathListSeparator)+os.Getenv("PATH"))
			t.Setenv("STATBUS_TEST_DOCKER_LOG", logPath)
			t.Setenv("STATBUS_TEST_DB_STATE", tc.dbState)
			t.Setenv("STATBUS_TEST_APP_STATE", tc.appState)

			d := &Service{projDir: projDir}
			err := d.restoreDatabase(nil, snapshot)

			logBytes, readErr := os.ReadFile(logPath)
			if readErr != nil {
				t.Fatal(readErr)
			}
			var wrote bool
			for _, line := range strings.Split(string(logBytes), "\n") {
				if strings.HasPrefix(line, "run --rm") && strings.Contains(line, ":/dest") {
					wrote = true
				}
			}
			if wrote != tc.wantWrite {
				t.Fatalf("snapshot written into the volume = %v, want %v\ndocker calls:\n%s", wrote, tc.wantWrite, logBytes)
			}
			if tc.wantLive == nil {
				if err != nil {
					t.Fatalf("restoreDatabase = %v, want nil", err)
				}
				return
			}
			var live *RecoveryClientsLiveError
			if !errors.As(err, &live) {
				t.Fatalf("restoreDatabase = %v, want a RecoveryClientsLiveError naming %v", err, tc.wantLive)
			}
			got := slices.Clone(live.Services)
			slices.Sort(got)
			if !slices.Equal(got, tc.wantLive) {
				t.Fatalf("live services = %v, want %v", got, tc.wantLive)
			}
			if !live.SnapshotNotRestored {
				t.Fatalf("the error must say the snapshot was not restored: %+v", live)
			}
		})
	}
}
