package upgrade

import (
	"errors"
	"strings"
	"testing"
)

// TestHandoverKeepsTheSwapOrder: routing the handover through
// dockerRuntime.Handover keeps the old sequence: procure ./sb, then the
// upgrader's Commit (C5 kill site, post-swap stamp, progress close), then
// exit 42 under systemd or the inline re-exec.
func TestHandoverKeepsTheSwapOrder(t *testing.T) {
	sources := packageGoSources(t)
	handover := extractFuncBody(t, string(sources["exec.go"]), "func (r dockerRuntime) Handover(")
	order := []string{"d.replaceBinaryOnDisk(plan.Version, progress)", "plan.Commit()", "os.Exit(42)", "d.prepareInheritedUpgradeLockForExec()", "syscall.Exec(sbPath, os.Args, os.Environ())"}
	assertInOrder(t, "dockerRuntime.Handover", handover, order)

	execute := extractFuncBody(t, string(sources["service.go"]), "func (d *Service) executeUpgrade(")
	commit := []string{"d.runtime().Handover(ctx, HandoverPlan{", `inject.KillHere("killed-by-system-during-binary-swap")`, "d.updateFlagNewSbSwapped(backupPath)", `progress.Write("  Old binary exiting so the new binary can take over ...")`, "progress.Close()", "case handoverStageProcure:", "case handoverStageCommit:"}
	assertInOrder(t, "executeUpgrade handover", execute, commit)
}

func assertInOrder(t *testing.T, where, body string, want []string) {
	t.Helper()
	from := 0
	for _, w := range want {
		idx := strings.Index(body[from:], w)
		if idx < 0 {
			t.Fatalf("%s: %q missing after offset %d", where, w, from)
		}
		from += idx + len(w)
	}
}

// TestHandoverErrorKeepsTheUnderlyingText: callers report the procure,
// commit and transfer errors exactly as before.
func TestHandoverErrorKeepsTheUnderlyingText(t *testing.T) {
	inner := errors.New("exec into new binary at /x/sb: permission denied")
	err := error(&handoverError{stage: handoverStageTransfer, err: inner})
	if err.Error() != inner.Error() || !errors.Is(err, inner) {
		t.Fatalf("handoverError = %q, want %q wrapping it", err, inner)
	}
}
