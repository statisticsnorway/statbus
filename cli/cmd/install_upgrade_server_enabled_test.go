package cmd

import (
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// On a server, crash recovery starts the upgrader again only when systemd
// calls its unit "enabled", the state ./sb upgrader install leaves. Other
// states is-enabled answers with exit 0 (static, alias, indirect,
// generated, transient, enabled-runtime) leave it stopped: the server's
// rule before the upgrader had a Kubernetes manager was the exit status,
// and the unit has none of those states.
func TestServerCrashRecoveryStartsOnlyAnEnabledUpgrader(t *testing.T) {
	t.Setenv(platform.PodVariable, "")
	for state, wantStart := range map[string]bool{"enabled": true, "static": false, "disabled": false} {
		f := installFakeSystemd(t)
		upgraderSystemctl = func(args ...string) (string, error) {
			if len(args) > 0 && args[0] == "is-enabled" {
				f.calls = append(f.calls, args)
				return state + "\n", nil
			}
			return f.run(args...)
		}
		restart := stopRestartUpgradeUnit(t.TempDir(), "statbus-upgrader@test.service", true)
		f.calls = nil
		restart()
		started := false
		for _, c := range f.calls {
			if strings.Join(c, " ") == "start statbus-upgrader@test.service" {
				started = true
			}
		}
		if started != wantStart {
			t.Errorf("is-enabled %s: started=%v, want %v (calls %v)", state, started, wantStart, f.calls)
		}
	}
}
