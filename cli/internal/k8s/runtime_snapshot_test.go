package k8s

import (
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// The pre-upgrade snapshot belongs to the upgrader, as the server's helper
// container leaves it (upgrade exec.go rsyncShell): owned by the pod's user,
// directories rwxr-xr-x and files rw-r--r--, so the upgrader writes its
// operator-configuration snapshot into it and prunes it later. pgdata/ is
// postgres's, mode 0700; the box walk of 2026-12-05 rolled back an upgrade
// because the copy kept that mode and owner.
func TestSnapshotDataBelongsToTheUpgrader(t *testing.T) {
	out, err := exec.Command("rsync", "--version").Output()
	if err != nil || !strings.HasPrefix(string(out), "rsync  version 3") {
		t.Skip("GNU rsync 3 (the upgrader image's) is not the rsync on PATH")
	}
	data := t.TempDir()
	pg := filepath.Join(data, "pgdata")
	if err := os.MkdirAll(filepath.Join(pg, "base", "1"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pg, "base", "1", "1259"), []byte("page"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{pg, filepath.Join(pg, "base"), filepath.Join(pg, "base", "1")} {
		if err := os.Chmod(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	dest := filepath.Join(t.TempDir(), "pre-upgrade-syncing")
	if err := os.Mkdir(dest, 0o755); err != nil {
		t.Fatal(err)
	}
	g := &GitRuntime{Upgrade: &Upgrade{DataDir: data}}
	if _, err := g.SnapshotData(io.Discard, dest, ""); err != nil {
		t.Fatal(err)
	}

	want := map[string]os.FileMode{
		".":           os.ModeDir | 0o755,
		"base":        os.ModeDir | 0o755,
		"base/1":      os.ModeDir | 0o755,
		"base/1/1259": 0o644,
	}
	for rel, mode := range want {
		info, err := os.Stat(filepath.Join(dest, rel))
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode() != mode {
			t.Errorf("%s mode = %v, want %v", rel, info.Mode(), mode)
		}
		st := info.Sys().(*syscall.Stat_t)
		if int(st.Uid) != os.Getuid() || int(st.Gid) != os.Getgid() {
			t.Errorf("%s owner = %d:%d, want %d:%d", rel, st.Uid, st.Gid, os.Getuid(), os.Getgid())
		}
	}
}
