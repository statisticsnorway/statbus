package upgrade

import (
	"bytes"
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

// A server's bundle carries the journal once, as a section of the services
// (dockerRuntime.ServiceSections), titled as the pod's is.
func TestServerBundleCarriesTheJournalOnce(t *testing.T) {
	dir := t.TempDir()
	script := filepath.Join(dir, "journalctl")
	if err := os.WriteFile(script, []byte("#!/bin/sh\necho JOURNAL-LINE\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	var journal []string
	for _, s := range (dockerRuntime{projDir: dir}).ServiceSections(context.Background()) {
		if strings.Contains(s.Body, "JOURNAL-LINE") {
			journal = append(journal, s.Title)
		}
	}
	if strings.Join(journal, "|") != UpgraderJournalTitle {
		t.Fatalf("sections with the journal = %q, want [%q]", journal, UpgraderJournalTitle)
	}
	var buf bytes.Buffer
	WriteBundleSections(context.Background(), &buf, dockerRuntime{projDir: dir}, dir, 0, "{}", filepath.Join(dir, "none.log"), TriggerAdhoc)
	if n := strings.Count(buf.String(), "JOURNAL-LINE"); n != 1 {
		t.Fatalf("bundle carries the journal %d times, want 1:\n%s", n, buf.String())
	}
}
