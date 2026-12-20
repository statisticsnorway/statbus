package upgrade

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// registryRuntime is the Kubernetes runtime as far as procuring ./sb goes:
// it takes every release from the site's registry and records the
// statbus-sb tag it was asked for.
type registryRuntime struct {
	Runtime
	asked []string
}

func (r *registryRuntime) ReleaseFromRegistry() bool { return true }

func (r *registryRuntime) ProcureSb(short, _ string, sbPath string) error {
	r.asked = append(r.asked, short)
	return os.WriteFile(sbPath, []byte("#!/bin/sh\necho 'sb from statbus-sb:"+short+"'\n"), 0o755)
}

// On Kubernetes a tagged target and a commit target both get ./sb from the
// commit's statbus-sb image in the site's registry, with GitHub unreachable
// (task cdmzy6): a site whose Git and registry are its own mirrors upgrades
// to a release.
func TestProcureTargetSbFromRegistryWithoutGitHub(t *testing.T) {
	fetchManifest = func(version string) (*Manifest, error) {
		t.Errorf("GitHub release manifest requested for %s", version)
		return nil, errors.New("github.com unreachable")
	}
	t.Cleanup(func() { fetchManifest = FetchManifest })

	dir := t.TempDir()
	git := func(args ...string) string {
		cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"}, args...)...)
		cmd.Dir = dir
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "-q")
	git("commit", "-q", "--allow-empty", "-m", "target")
	sha := git("rev-parse", "HEAD")
	short := git("rev-parse", "--short=8", "HEAD")

	for _, target := range []string{"v2026.12.0", short} {
		t.Run(target, func(t *testing.T) {
			sb := filepath.Join(dir, "sb")
			if err := os.WriteFile(sb, []byte("#!/bin/sh\necho 'sb commit 00000000'\n"), 0o755); err != nil {
				t.Fatal(err)
			}
			rt := &registryRuntime{}
			d := &Service{projDir: dir, rt: rt}
			if _, err := d.procureTargetSb(sha, target, &ProgressLog{projDir: dir}); err != nil {
				t.Fatalf("procure ./sb for %s: %v", target, err)
			}
			if len(rt.asked) != 1 || rt.asked[0] != short {
				t.Fatalf("statbus-sb tags asked: %v, want [%s]", rt.asked, short)
			}
			got, _ := os.ReadFile(sb)
			if want := "sb from statbus-sb:" + short; !strings.Contains(string(got), want) {
				t.Fatalf("./sb is %q, want %q", got, want)
			}
			if d.releaseFromGitHub(target) {
				t.Fatalf("%s is taken from GitHub on the registry runtime", target)
			}
		})
	}
}
