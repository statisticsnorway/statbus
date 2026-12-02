package release

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// 07334c: stable is refused until the RC's release carries hand-written notes.

func TestNotesAreWritten(t *testing.T) {
	cases := []struct {
		name string
		body string
		want bool
	}{
		{"generated, compare link only", "**Full Changelog**: https://github.com/statisticsnorway/statbus/compare/v2026.12.1-rc.01...v2026.12.1-rc.02", false},
		{"generated with pull requests", "## What's Changed\n* Fix x by @a in https://github.com/statisticsnorway/statbus/pull/12\n\n## New Contributors\n* @a made their first contribution in https://github.com/statisticsnorway/statbus/pull/12\n\n**Full Changelog**: https://github.com/statisticsnorway/statbus/compare/v1...v2", false},
		{"empty", "", false},
		{"hand-written", "## StatBus v2026.12.2-rc.01\n\n### Users\n- Deleting a user removes the account.\n\n**Full Changelog**: https://github.com/statisticsnorway/statbus/compare/v2026.12.1...v2026.12.2-rc.01", true},
	}
	for _, c := range cases {
		if got := NotesAreWritten(c.body); got != c.want {
			t.Errorf("%s: NotesAreWritten = %v, want %v", c.name, got, c.want)
		}
	}
}

func notesServer(t *testing.T, status int, body string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasSuffix(r.URL.Path, "/releases/tags/v2026.12.2-rc.01") {
			t.Errorf("unexpected path %s", r.URL.Path)
		}
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
}

func TestCheckReleaseNotes_Generated(t *testing.T) {
	srv := notesServer(t, http.StatusOK, `{"body":"**Full Changelog**: https://github.com/statisticsnorway/statbus/compare/v2026.12.1...v2026.12.2-rc.01"}`)
	defer srv.Close()
	notes, err := checkReleaseNotesAt(srv.URL, "v2026.12.2-rc.01")
	if err != nil || notes.Written {
		t.Fatalf("generated notes: got written=%v err=%v, want written=false err=nil", notes.Written, err)
	}
}

func TestCheckReleaseNotes_Written(t *testing.T) {
	srv := notesServer(t, http.StatusOK, `{"body":"## StatBus v2026.12.2-rc.01\n\n### Users\n- Deleting a user removes the account."}`)
	defer srv.Close()
	notes, err := checkReleaseNotesAt(srv.URL, "v2026.12.2-rc.01")
	if err != nil || !notes.Written || !strings.Contains(notes.Body, "### Users") {
		t.Fatalf("written notes: got written=%v err=%v body=%q", notes.Written, err, notes.Body)
	}
}

func TestCheckReleaseNotes_NoRelease(t *testing.T) {
	srv := notesServer(t, http.StatusNotFound, `{"message":"Not Found"}`)
	defer srv.Close()
	_, err := checkReleaseNotesAt(srv.URL, "v2026.12.2-rc.01")
	if err == nil || !strings.Contains(err.Error(), "no GitHub release for v2026.12.2-rc.01") {
		t.Fatalf("missing release: got err=%v", err)
	}
}

func TestReleaseNotesFile(t *testing.T) {
	if got := ReleaseNotesFile("v2026.12.2-rc.01"); got != "tmp/release-notes-v2026.12.2-rc.01.md" {
		t.Fatalf("ReleaseNotesFile = %q", got)
	}
}
