package upgrade

import (
	"os"
	"path/filepath"
	"testing"
)

// seedHeldPreSwapFlag holds a PreSwap marker for d, as executeUpgrade does
// before the binary swap.
func seedHeldPreSwapFlag(t *testing.T, d *Service) {
	t.Helper()
	lock, err := acquireFlock(d.projDir, UpgradeFlag{ID: 31, CommitSHA: "a822470e", Holder: HolderService, Phase: PhaseOldSbUpgrading})
	if err != nil {
		t.Fatalf("seed flag: %v", err)
	}
	d.flagLock = lock
	t.Cleanup(func() { lock.Close() })
}

func writeSb(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
}

func readSb(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		return "<absent>"
	}
	return string(b)
}

// TestBinarySwapRecord_RecoveryPutsSourceSbBack (2rex64): a kill between the
// ./sb swap and the PostSwap stamp leaves a PreSwap flag with no snapshot. The
// swap record written before the swap is what tells the rollback that ./sb
// moved: it restores ./sb.old as ./sb, and the flag stays PreSwap with an empty
// BackupPath (STATBUS-228), so the database is not restored.
func TestBinarySwapRecord_RecoveryPutsSourceSbBack(t *testing.T) {
	d := &Service{projDir: t.TempDir()}
	sb := filepath.Join(d.projDir, "sb")
	writeSb(t, sb, "source")
	writeSb(t, sb+".old", "prior-attempt") // stale, from an earlier rolled-back attempt
	seedHeldPreSwapFlag(t, d)

	if err := d.recordBinarySwapStarted(); err != nil {
		t.Fatalf("recordBinarySwapStarted: %v", err)
	}
	flag, err := ReadFlagFile(d.projDir)
	if err != nil || flag == nil {
		t.Fatalf("read flag: %v %v", flag, err)
	}
	if !flag.BinarySwapStarted || flag.Phase != PhaseOldSbUpgrading || flag.BackupPath != "" {
		t.Fatalf("after the record: BinarySwapStarted=%v Phase=%q BackupPath=%q, want true, PreSwap, empty", flag.BinarySwapStarted, flag.Phase, flag.BackupPath)
	}
	if got := readSb(t, sb+".old"); got != "<absent>" {
		t.Fatalf("./sb.old before the swap = %q, want absent: only this attempt's source may sit there", got)
	}

	// The swap: source moves to ./sb.old, the target takes ./sb. Then the kill.
	if err := os.Rename(sb, sb+".old"); err != nil {
		t.Fatal(err)
	}
	writeSb(t, sb, "target")

	d.restoreRecordedBinarySwap(&ProgressLog{projDir: d.projDir})
	if got := readSb(t, sb); got != "source" {
		t.Errorf("./sb after recovery = %q, want the source binary", got)
	}
}

// TestBinarySwapRecord_AbsentLeavesSbAlone: without the record the swap never
// began, so ./sb is the source and any ./sb.old belongs to another attempt.
func TestBinarySwapRecord_AbsentLeavesSbAlone(t *testing.T) {
	d := &Service{projDir: t.TempDir()}
	sb := filepath.Join(d.projDir, "sb")
	writeSb(t, sb, "source")
	writeSb(t, sb+".old", "prior-attempt")
	seedHeldPreSwapFlag(t, d)

	d.restoreRecordedBinarySwap(&ProgressLog{projDir: d.projDir})
	if got := readSb(t, sb); got != "source" {
		t.Errorf("./sb = %q, want the untouched source", got)
	}
}
