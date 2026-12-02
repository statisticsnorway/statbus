package release

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
)

// ReleaseNotesFile is where the notes for a release are written before they are published with
// `gh release edit <tag> --notes-file <file>` (doc/releases.md): one file per tag, under tmp/.
func ReleaseNotesFile(tag string) string {
	return fmt.Sprintf("tmp/release-notes-%s.md", tag)
}

// ReleaseNotes is a GitHub release's body and whether it is hand-written.
type ReleaseNotes struct {
	Body string
	// Written is true when the body says more than GitHub's generated notes: release.yaml creates
	// every release with --generate-notes, which for this repository is only a "**Full
	// Changelog**: <compare url>" line (plus "What's Changed" pull-request bullets when there are
	// pull requests). Hand-written notes have text of their own besides those lines.
	Written bool
}

// generatedNotesLine reports whether a line of a release body is one GitHub's generated notes
// produce: the Full Changelog link, the "What's Changed" and "New Contributors" headings, and
// their pull-request bullets.
func generatedNotesLine(line string) bool {
	l := strings.TrimSpace(line)
	switch {
	case l == "":
		return true
	case strings.HasPrefix(l, "**Full Changelog**"):
		return true
	case l == "## What's Changed" || l == "## New Contributors":
		return true
	case strings.HasPrefix(l, "* ") && strings.Contains(l, "/pull/"):
		return true
	case strings.HasPrefix(l, "* @") && strings.Contains(l, "made their first contribution"):
		return true
	}
	return false
}

// NotesAreWritten reports whether a release body is hand-written: it has a line GitHub's
// generated notes would not produce.
func NotesAreWritten(body string) bool {
	for _, line := range strings.Split(body, "\n") {
		if !generatedNotesLine(line) {
			return true
		}
	}
	return false
}

// CheckReleaseNotes reads the GitHub release for tag and says whether it carries hand-written
// notes. The error names what could not be read (no release for the tag yet, GitHub unreachable).
func CheckReleaseNotes(tag string) (ReleaseNotes, error) {
	return checkReleaseNotesAt("https://api.github.com", tag)
}

// checkReleaseNotesAt is the testable inner variant; apiBase is the GitHub API root.
func checkReleaseNotesAt(apiBase, tag string) (ReleaseNotes, error) {
	url := fmt.Sprintf("%s/repos/%s/%s/releases/tags/%s", apiBase, githubOrg, githubRepo, tag)
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return ReleaseNotes{}, fmt.Errorf("build request: %w", err)
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "statbus-release-check")
	if auth := githubAuthHeader(); auth != "" {
		req.Header.Set("Authorization", auth)
	}
	resp, err := httpClient().Do(req)
	if err != nil {
		return ReleaseNotes{}, fmt.Errorf("request failed: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode == http.StatusNotFound {
		return ReleaseNotes{}, fmt.Errorf("no GitHub release for %s yet", tag)
	}
	if resp.StatusCode != http.StatusOK {
		return ReleaseNotes{}, fmt.Errorf("GitHub API returned HTTP %d", resp.StatusCode)
	}
	var release struct {
		Body string `json:"body"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&release); err != nil {
		return ReleaseNotes{}, fmt.Errorf("decode response: %w", err)
	}
	return ReleaseNotes{Body: release.Body, Written: NotesAreWritten(release.Body)}, nil
}
