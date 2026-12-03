package upgrade

import (
	"bytes"
	"os"
	"strings"
	"testing"
	"time"
)

func TestNewInstallLogSameStartPreservesEarlierAttribution(t *testing.T) {
	dir := t.TempDir()
	start := time.Date(2026, 10, 6, 13, 0, 0, 0, time.UTC)
	first := NewInstallLog(dir, "v2026.10.0", start)
	first.Write("original completion timestamp, witness and event references")
	first.Close()
	before, err := os.ReadFile(first.AbsPath())
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{first.RelPath(): true}
	for range 2 {
		retry := NewInstallLog(dir, "v2026.10.0", start)
		retry.Close()
		if seen[retry.RelPath()] || !strings.HasPrefix(retry.RelPath(), "20261006T130000Z-0-v2026.10.0-") {
			t.Fatalf("retry path=%s, want a distinct name with the same start", retry.RelPath())
		}
		seen[retry.RelPath()] = true
		after, err := os.ReadFile(first.AbsPath())
		if err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(before, after) {
			t.Fatal("same-start retry overwrote original attribution")
		}
	}
}
