package upgrade

import "testing"

// TestClearFlagStepHistory_KeepsRollbackDirection: Step rollback is the
// durable direction of a rollback, not only the last step tried
// (routeHeldRecoveryFlag routes on it). The ./sb install un-park clears the
// death history for a fresh attempt, and it must keep that direction, or a
// held rollback (rollback-restore-failed, rollback-schema-floor-failed,
// rollback-clients-live) falls through to phase routing and stops at
// FLAG_PHASE_UNKNOWN instead of retrying the rollback (hug 1395y7, flux
// 2026-12-03 10:54). The fresh attempt still has no prior death, so a single
// further death mid-rollback does not count as two.
func TestClearFlagStepHistory_KeepsRollbackDirection(t *testing.T) {
	for _, phase := range []string{PhaseRollbackRestoreFailed, PhaseRollbackSchemaFloorFailed, PhaseRollbackClientsLive, PhaseNewSbUpgrading} {
		dir := t.TempDir()
		lock, err := acquireFlock(dir, UpgradeFlag{
			ID: 20, CommitSHA: "a08af51d", Holder: HolderService, Phase: phase,
			Step: StepRollback, PriorDeathStep: StepRollback,
		})
		if err != nil {
			t.Fatalf("seed flag: %v", err)
		}
		lock.Close()

		d := &Service{projDir: dir}
		if err := d.ClearFlagStepHistory(); err != nil {
			t.Fatalf("%s: ClearFlagStepHistory: %v", phase, err)
		}
		got, err := ReadFlagFile(dir)
		if err != nil || got == nil {
			t.Fatalf("%s: read flag: got=%v err=%v", phase, got, err)
		}
		if routeHeldRecoveryFlag(*got) != recoveryRouteRollback {
			t.Errorf("%s: after the un-park the marker routes %v (Step %q), want recoveryRouteRollback", phase, routeHeldRecoveryFlag(*got), got.Step)
		}
		if got.PriorDeathStep != "" || rollbackResumeIsTerminal(got.Step, got.PriorDeathStep) {
			t.Errorf("%s: PriorDeathStep %q: the granted attempt must start with no prior death", phase, got.PriorDeathStep)
		}
	}
}

// TestRouteHeldRollbackPhaseWithoutStep: a held rollback phase routes to the
// rollback even when its marker has no Step (one cleared by an un-park before
// 1395y7, as on flux): those phases are written only by a rollback.
func TestRouteHeldRollbackPhaseWithoutStep(t *testing.T) {
	for _, phase := range []string{PhaseRollbackRestoreFailed, PhaseRollbackSchemaFloorFailed, PhaseRollbackClientsLive} {
		if got := routeHeldRecoveryFlag(UpgradeFlag{ID: 20, Holder: HolderService, Phase: phase}); got != recoveryRouteRollback {
			t.Errorf("%s without Step routes %v, want recoveryRouteRollback", phase, got)
		}
	}
	if got := routeHeldRecoveryFlag(UpgradeFlag{ID: 20, Holder: HolderService, Phase: PhaseNewSbUpgrading}); got != recoveryRouteObservedState {
		t.Errorf("new-sb-upgrading without Step routes %v, want recoveryRouteObservedState", got)
	}
}
