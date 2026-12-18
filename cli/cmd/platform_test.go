package cmd

import (
	"bytes"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// runWithPlatformFlags runs installCmd as `sb install <flags>` would after
// the root parsed them: the flags set, the root's hook run, then RunE.
func runWithPlatformFlags(t *testing.T, flags ...string) (string, error) {
	t.Helper()
	for _, f := range []string{"server", "k8s"} {
		if err := rootCmd.PersistentFlags().Set(f, "false"); err != nil {
			t.Fatal(err)
		}
	}
	for _, f := range flags {
		if err := rootCmd.PersistentFlags().Set(strings.TrimPrefix(f, "--"), "true"); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() {
		_ = rootCmd.PersistentFlags().Set("server", "false")
		_ = rootCmd.PersistentFlags().Set("k8s", "false")
		platform.Force("")
	})
	var stderr bytes.Buffer
	installCmd.SetErr(&stderr)
	t.Cleanup(func() { installCmd.SetErr(nil) })
	forcePlatform(installCmd)
	err := installCmd.RunE(installCmd, nil)
	return stderr.String(), err
}

// observeInstallPaths replaces sb install's two platform paths with
// recorders and returns what ran.
func observeInstallPaths(t *testing.T) *[]string {
	t.Helper()
	var ran []string
	origServer, origK8s := installServerPath, installK8sPath
	installServerPath = func() error { ran = append(ran, "server"); return nil }
	installK8sPath = func() error { ran = append(ran, "k8s"); return nil }
	t.Cleanup(func() { installServerPath, installK8sPath = origServer, origK8s })
	return &ran
}

// --server and --k8s choose sb install's path as stated, whatever the
// machine looks like: in the upgrader pod, on a server, and where
// detection finds nothing.
func TestInstallTakesTheFlagsPlatform(t *testing.T) {
	for _, c := range []struct {
		name  string
		inPod bool
		path  string // PATH: what detection would see
		flag  string
		want  string
	}{
		{"--server in the pod", true, "", "--server", "server"},
		{"--k8s in the pod", true, "", "--k8s", "k8s"},
		{"--k8s with nothing to detect", false, t.TempDir(), "--k8s", "k8s"},
		{"--server with nothing to detect", false, t.TempDir(), "--server", "server"},
	} {
		t.Run(c.name, func(t *testing.T) {
			if c.inPod {
				t.Setenv(platform.PodVariable, platform.PodValue)
			} else {
				t.Setenv(platform.PodVariable, "")
				t.Setenv("PATH", c.path)
			}
			ran := observeInstallPaths(t)
			if _, err := runWithPlatformFlags(t, c.flag); err != nil {
				t.Fatalf("sb install %s: %v", c.flag, err)
			}
			if len(*ran) != 1 || (*ran)[0] != c.want {
				t.Fatalf("sb install %s ran %v, want the %s path", c.flag, *ran, c.want)
			}
		})
	}
}

// Without a flag sb install detects: the pod's variable is Kubernetes; a
// machine with nothing to detect fails, naming the flags, and runs no path.
func TestInstallDetectsWithoutAFlag(t *testing.T) {
	t.Setenv(platform.PodVariable, platform.PodValue)
	ran := observeInstallPaths(t)
	if _, err := runWithPlatformFlags(t); err != nil || len(*ran) != 1 || (*ran)[0] != "k8s" {
		t.Fatalf("sb install in the pod ran %v (%v), want the k8s path", *ran, err)
	}

	t.Setenv(platform.PodVariable, "")
	t.Setenv("PATH", t.TempDir())
	*ran = nil
	stderr, err := runWithPlatformFlags(t)
	if err == nil || len(*ran) != 0 {
		t.Fatalf("sb install with nothing to detect ran %v (%v), want no path and an error", *ran, err)
	}
	if !strings.Contains(stderr, "no platform found") || !strings.Contains(stderr, "--server or --k8s") {
		t.Fatalf("stderr = %q, want detection's error naming the flags", stderr)
	}
}

// --k8s on a machine that is not the upgrader pod runs the Kubernetes path,
// which fails with its own message: where sb install runs on Kubernetes.
func TestInstallK8sOutsideThePodSaysWhereToRunIt(t *testing.T) {
	t.Setenv(platform.PodVariable, "")
	stderr, err := runWithPlatformFlags(t, "--k8s")
	if err == nil || !strings.Contains(stderr, "on Kubernetes, sb install runs in the statbus-upgrader pod") {
		t.Fatalf("sb install --k8s outside the pod: %v, stderr %q", err, stderr)
	}
}

// sb platform shows the forced platform and what detection found beside it.
func TestPlatformCommandShowsForcedAndDetected(t *testing.T) {
	t.Setenv(platform.PodVariable, platform.PodValue)
	for _, c := range []struct{ flags, want string }{
		{"", "k8s (detected)\n  STATBUS_PLATFORM=kubernetes: the statbus-upgrader pod\n"},
		{"--server", "server (forced by --server)\ndetected: k8s\n  STATBUS_PLATFORM=kubernetes: the statbus-upgrader pod\n"},
	} {
		_ = rootCmd.PersistentFlags().Set("server", "false")
		if c.flags != "" {
			_ = rootCmd.PersistentFlags().Set("server", "true")
		}
		var out bytes.Buffer
		platformCmd.SetOut(&out)
		forcePlatform(platformCmd)
		if err := platformCmd.RunE(platformCmd, nil); err != nil {
			t.Fatal(err)
		}
		if out.String() != c.want {
			t.Fatalf("sb platform %s =\n%s\nwant\n%s", c.flags, out.String(), c.want)
		}
	}
	_ = rootCmd.PersistentFlags().Set("server", "false")
	platformCmd.SetOut(nil)
	platform.Force("")
}
