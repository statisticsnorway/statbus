package upgrade

import (
	"context"
	"strings"
	"testing"
)

// flagReadingHost returns the program like the Kubernetes host and records
// the marker as it stood when the source was committed: the moment the
// source's upgrader can replace this process.
type flagReadingHost struct {
	recordingHost
	dir  string
	seen *UpgradeFlag
}

func (h *flagReadingHost) ReturnToSource(_ context.Context, _ string) error {
	f, err := ReadFlagFile(h.dir)
	if err != nil {
		return err
	}
	h.seen = f
	return nil
}

// A rollback resumed after a real death (Step and PriorDeathStep both
// rollback) hands the site to the source's upgrader on a program-keeping
// host. That handover is the design, not a second death: the source's
// upgrader must continue the rollback, not stop at RESTORE-BROKE.
func TestReturnToSourceHandoverIsNotARollbackDeath(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) string {
		out, err := runCommandOutput(dir, "git", args...)
		if err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
		return strings.TrimSpace(out)
	}
	git("init", "-q", "-b", "master")
	git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "source")
	seed := UpgradeFlag{ID: 1, CommitSHA: "abc123", Holder: HolderService, Phase: PhaseNewSbUpgrading, Step: StepRollback, PriorDeathStep: StepRollback}
	lock, err := acquireFlock(dir, seed)
	if err != nil {
		t.Fatal(err)
	}
	d := &Service{projDir: dir, flagLock: lock}
	h := &flagReadingHost{dir: dir}
	d.UseHost(h)
	if out, err := d.pinPreUpgrade(dir); err != nil {
		t.Fatalf("pin: %v %s", err, out)
	}
	if err := d.restoreGitState("", nil); err != nil {
		t.Fatal(err)
	}
	d.flagLock = nil
	lock.Close()
	if h.seen == nil {
		t.Fatal("the host never returned the site to the source")
	}
	if h.seen.Step != StepRollback || h.seen.PriorDeathStep != "" {
		t.Fatalf("marker at the handover: step=%q prior=%q, want step rollback with no prior death", h.seen.Step, h.seen.PriorDeathStep)
	}
	if rollbackResumeIsTerminal(h.seen.Step, h.seen.PriorDeathStep) {
		t.Fatal("the source's upgrader would stop the rollback as RESTORE-BROKE after a planned handover")
	}
}

// When the held marker cannot be rewritten, the site is not handed over:
// the error is returned before the source is committed, since a handover
// with the history uncleared would end at RESTORE-BROKE.
func TestReturnToSourceDoesNotHandOverWhenTheHistoryCannotBeCleared(t *testing.T) {
	dir := t.TempDir()
	if out, err := runCommandOutput(dir, "git", "init", "-q", "-b", "master"); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	if out, err := runCommandOutput(dir, "git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "source"); err != nil {
		t.Fatalf("git commit: %v %s", err, out)
	}
	seed := UpgradeFlag{ID: 1, CommitSHA: "abc123", Holder: HolderService, Phase: PhaseNewSbUpgrading, Step: StepRollback, PriorDeathStep: StepRollback}
	lock, err := acquireFlock(dir, seed)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	d := &Service{projDir: dir, flagLock: lock}
	h := &flagReadingHost{dir: dir}
	d.UseHost(h)
	if out, err := d.pinPreUpgrade(dir); err != nil {
		t.Fatalf("pin: %v %s", err, out)
	}
	lock.file.Close() // the held marker can no longer be rewritten
	err = d.restoreGitState("", nil)
	if err == nil || !strings.Contains(err.Error(), "clear the rollback death history") {
		t.Fatalf("restoreGitState = %v, want the failed clear", err)
	}
	if h.seen != nil {
		t.Fatal("the site was handed over to the source's upgrader with the death history uncleared")
	}
}
