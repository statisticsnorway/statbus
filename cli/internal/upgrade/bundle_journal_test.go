package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The bundle's journal section reads the upgrader's user template units: on a
// server the upgrader is statbus-upgrader@USER.service in the user manager
// (ap7ydw), the same selection install's journal hints name.
func TestBundleJournalctlSelectsUserTemplateUnits(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "journalctl")
	if err := os.WriteFile(script, []byte("#!/bin/sh\nprintf 'ARGS %s\\n' \"$*\"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	body, ok := bundleJournalctlBody(context.Background())
	if !ok {
		t.Fatal("journalctl section skipped")
	}
	want := "ARGS --user -u statbus-upgrader@* -u statbus-upgrade@* -n 200 --no-pager"
	if !strings.Contains(body, want) {
		t.Fatalf("journalctl args:\n%s\nwant %q", body, want)
	}
}
