package maintenance

import (
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// repoRoot is the checkout this test runs in, the project directory Dir
// resolves against.
func repoRoot(t *testing.T) string {
	t.Helper()
	out, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Skipf("not in a git checkout: %v", err)
	}
	return strings.TrimSpace(string(out))
}

// relToRoot is path as git sees it, relative to the checkout.
func relToRoot(t *testing.T, root, path string) string {
	t.Helper()
	rel, err := filepath.Rel(root, path)
	if err != nil {
		t.Fatal(err)
	}
	return filepath.ToSlash(rel)
}

// Every checkout carries the folder, so a developer's ./sb start, which never
// runs ./sb install, mounts a folder owned by whoever cloned it. Docker
// creates a missing bind-mount source as root on Linux, and sb could then
// not write the health reading or run logs there.
func TestCheckoutCarriesTheFolder(t *testing.T) {
	root := repoRoot(t)
	folder := relToRoot(t, root, Dir(root))
	out, err := exec.Command("git", "-C", root, "ls-files", "--", folder).Output()
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(out)) == "" {
		t.Fatalf("a checkout has no %s/: git tracks nothing in it, so Docker creates it as root when Caddy starts", folder)
	}
}

// What StatBus writes into the folder stays out of git, so an install or
// upgrade leaves the checkout's git status clean.
func TestFolderContentsAreIgnored(t *testing.T) {
	root := repoRoot(t)
	written := []string{
		MarkerPath(root),
		LiveLogLinkPath(root),
		filepath.Join(LogsDir(root), "upgrade-1-abc.log"),
		filepath.Join(Dir(root), "monitor.json"),
		filepath.Join(Dir(root), "monitor.status"),
		filepath.Join(Dir(root), "monitor.critical"),
	}
	for _, path := range written {
		rel := relToRoot(t, root, path)
		if err := exec.Command("git", "-C", root, "check-ignore", "-q", "--no-index", "--", rel).Run(); err != nil {
			t.Errorf("%s is not ignored by git, so writing it makes the checkout dirty", rel)
		}
	}
}
