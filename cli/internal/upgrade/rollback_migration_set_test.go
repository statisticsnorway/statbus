package upgrade

import "testing"

// The restored snapshot is the source's database: its db.migration equals the
// source tree's migration set, and any difference is named (k7ajs4).
func TestMigrationSetMismatchEqualSetsPass(t *testing.T) {
	source := []int64{20260101000000, 20260102000000, 20260103000000}
	recorded := []int64{20260103000000, 20260101000000, 20260102000000}
	if err := migrationSetMismatch("470670e35abc", source, recorded); err != nil {
		t.Fatalf("equal sets: got %v, want nil", err)
	}
}

func TestMigrationSetMismatchNamesEveryDifference(t *testing.T) {
	source := []int64{20260101000000, 20260102000000, 20260103000000}
	// A stray target migration and an orphan recorded; one source migration absent.
	recorded := []int64{20260101000000, 20260103000000, 20261216182999, 19990101000000}
	err := migrationSetMismatch("470670e35abc", source, recorded)
	if err == nil {
		t.Fatal("differing sets: got nil, want a mismatch")
	}
	want := "ROLLBACK_MIGRATION_SET_MISMATCH: the restored db.migration differs from the source 470670e3's migrations: recorded but not in the source [19990101000000 20261216182999]; in the source but not recorded [20260102000000]"
	if err.Error() != want {
		t.Fatalf("mismatch message:\n got %s\nwant %s", err, want)
	}
}
