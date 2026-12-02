package cmd

import (
	"errors"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/install"
)

// ck1crs: ./sb install on a server without internet, with an upgrade
// scheduled, repairs the box as it is (the step table runs and its completion
// supersedes the scheduled row) instead of handing over to an upgrade that
// cannot download anything.
func TestDispatchScheduledUpgradeWithoutInternetRepairsInstead(t *testing.T) {
	restore := probeScheduledUpgradeUpstream
	t.Cleanup(func() { probeScheduledUpgradeUpstream = restore })
	probeScheduledUpgradeUpstream = func() error { return errors.New("cannot reach github.com: refused") }

	detail := &install.Detail{
		ScheduledRowID:    13,
		TargetCommitSHA:   "cd47eedccfcbd6eeda69d10bd04777e14d3dda38",
		TargetDisplayName: "cd47eedc",
	}
	handled, err := dispatchInstallState(t.TempDir(), install.StateScheduledUpgrade, detail)
	if handled || err != nil {
		t.Fatalf("dispatch = (handled=%v, err=%v), want (false, nil): the step table repairs the box", handled, err)
	}
}
