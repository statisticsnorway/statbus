package cmd

import "testing"

// STATBUS-392: one function answers "release build or source build" from the
// binary's version stamp, and start, restart and command visibility all use
// it (doc/sb-build-identity.md). A tag is a release build; a git-describe
// suffix, "dev" or empty is a source build.
func TestBuildIdentityDecision_STATBUS392(t *testing.T) {
	for _, v := range []string{
		"v2026.10.3",
		"v2026.10.3-rc.01",
		"v2026.9.12-rc.1",
	} {
		if !isReleaseBuildVersion(v) {
			t.Errorf("isReleaseBuildVersion(%q) = false, want a release build", v)
		}
	}
	for _, v := range []string{
		"v2026.10.3-37-g0fb37f201", // git describe between tags
		"v2026.10.3-1-g1234567",
		"dev",
		"",
		"local",
		"v2026.10.3-dirty",
	} {
		if isReleaseBuildVersion(v) {
			t.Errorf("isReleaseBuildVersion(%q) = true, want a source build", v)
		}
	}
}

// A box installed with install.sh --commit runs the per-commit statbus-sb
// image: version is the commit's 8-hex label and build is "published", so
// start/restart use the published images (--no-build, pull if pruned), as
// smoke's commit run 46977426637 needed. A source build keeps building, even
// when a shallow clone's git describe yields a bare short SHA, and so does
// this checkout's own ./sb (git describe between tags).
func TestPublishedCommitImageIsAReleaseBuild(t *testing.T) {
	const sha = "bbfbfb11f3df78de0c612439b8231a75861ed316"
	if !isPublishedBuild("bbfbfb11", "published", sha) {
		t.Error("the published per-commit sb image must run its published images")
	}
	if !isPublishedBuild("v2026.10.3-rc.01", "source", sha) {
		t.Error("a release tag stays a release build whatever its build origin")
	}
	for _, tc := range []struct{ version, build, sha string }{
		{"bbfbfb11", "source", sha},                       // shallow clone: describe --always
		{"bbfbfb1", "source", sha},                        // default 7-hex abbreviation
		{"v2026.12.2-rc.01-51-g15f68e6d1", "source", sha}, // this checkout's ./sb
		{"cd47eedc", "published", sha},                    // label of another commit
		{"bbfbfb11", "published", ""},                     // no commit identity
		{"dev", "published", sha},
	} {
		if isPublishedBuild(tc.version, tc.build, tc.sha) {
			t.Errorf("isPublishedBuild(%q, %q, %q) = true, want a source build", tc.version, tc.build, tc.sha)
		}
	}
}
