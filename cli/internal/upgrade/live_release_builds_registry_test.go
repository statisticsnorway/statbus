//go:build livedb

package upgrade

import (
	"context"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// A tagged candidate's release builds are judged from where this site gets
// its releases (Runtime.ReleaseFromRegistry). On Kubernetes a release is its
// commit's images in the site's registry, so a tag registered there, from a
// Git mirror with no GitHub Release (task 93hw46), has no release builds of
// its own to wait for: it is born ready, as an untagged commit is. On a
// server the GitHub Release is still to come: building.
//
// go test -tags livedb -count=1 -run TestTaggedCandidateReleaseBuilds ./internal/upgrade
func TestTaggedCandidateReleaseBuilds(t *testing.T) {
	for _, tc := range []struct {
		name string
		rt   Runtime
		want string
	}{
		{"registry", &registryRuntime{}, "ready"},
		{"server", nil, "building"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := NewService(findProjDir(t), false, "test", "")
			ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
			defer cancel()
			if err := d.loadConfig(); err != nil {
				t.Fatalf("loadConfig: %v", err)
			}
			if err := d.connect(ctx); err != nil {
				t.Fatalf("connect: %v", err)
			}
			defer d.Close()

			// The tag lives in a scratch repository: upsertCandidate
			// records a tag only on the commit git says it names.
			dir := t.TempDir()
			git := func(args ...string) string {
				cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"}, args...)...)
				cmd.Dir = dir
				out, err := cmd.CombinedOutput()
				if err != nil {
					t.Fatalf("git %v: %v\n%s", args, err, out)
				}
				return strings.TrimSpace(string(out))
			}
			git("init", "-q")
			git("commit", "-q", "--allow-empty", "-m", "mirror tag "+tc.name)
			tag := "v2099.01.0-rc.1"
			git("tag", tag)
			sha := git("rev-parse", "HEAD")
			d.projDir = dir
			d.rt = tc.rt

			t.Cleanup(func() {
				c, cc := context.WithTimeout(context.Background(), 10*time.Second)
				defer cc()
				_, _ = d.queryConn.Exec(c, `DELETE FROM public.upgrade WHERE commit_sha = $1`, sha)
			})
			if _, err := d.upsertCandidate(ctx, CommitSHA(sha), candidateMeta{
				committedAt: time.Now(), tags: []string{tag}, summary: "mirror tag", releaseStatus: "prerelease",
			}); err != nil {
				t.Fatalf("upsertCandidate: %v", err)
			}
			var got string
			if err := d.queryConn.QueryRow(ctx, `SELECT release_builds_status::text FROM public.upgrade WHERE commit_sha = $1`, sha).Scan(&got); err != nil {
				t.Fatal(err)
			}
			if got != tc.want {
				t.Fatalf("release_builds_status = %s, want %s", got, tc.want)
			}
		})
	}
}
