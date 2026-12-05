package cmd

import (
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/unitfloor"
	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// In the upgrader pod, ./sb install is the operator's repair or the
// upgrader's own post-upgrade fixup. The operator's install holds the
// lifecycle lock and stops the running upgrader; the fixup is the running
// upgrader's child (STATBUS_POST_UPGRADE_FIXUP=1), so it takes no lock and
// leaves its parent running, which hands over by exiting 42 when the fixup
// returns. The box walk of 2026-12-05 saw the fixup stop its own parent and
// wait for it until its 5-minute timeout.
func TestK8sInstallBeginStopsTheUpgraderOnlyForTheOperator(t *testing.T) {
	cases := []struct {
		name     string
		fixup    bool
		wantStop bool
		wantLock bool
	}{
		{name: "operator's install", fixup: false, wantStop: true, wantLock: true},
		{name: "upgrader's post-upgrade fixup", fixup: true, wantStop: false, wantLock: false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			projDir := withRunInstallDetectionHooks(t)
			t.Setenv("USER", "statbus")
			sysd := installFakeSystemd(t)
			origPlatform := installServicePlatform
			installServicePlatform = "linux"
			t.Cleanup(func() { installServicePlatform = origPlatform })
			u := sysd.unit(unitfloor.InstanceName("statbus"))
			u.loadState = "loaded"
			u.enabled = "enabled"
			u.activeState = "active"
			u.mainPID = 4242

			var release func()
			captureStdout(t, func() {
				var err error
				release, err = beginK8sInstall(projDir, tc.fixup)
				if err != nil {
					t.Fatalf("beginK8sInstall: %v", err)
				}
			})
			defer release()

			if stopped := u.stopCalls > 0; stopped != tc.wantStop {
				t.Fatalf("upgrader stopped = %v, want %v (calls %v)", stopped, tc.wantStop, sysd.calls)
			}
			flag, err := upgrade.ReadFlagFile(projDir)
			if err != nil {
				t.Fatal(err)
			}
			if locked := flag != nil; locked != tc.wantLock {
				t.Fatalf("lifecycle lock held = %v (%+v), want %v", locked, flag, tc.wantLock)
			}
			if tc.wantLock && flag.Holder != "install" {
				t.Fatalf("lock holder = %q, want install", flag.Holder)
			}
		})
	}
}
