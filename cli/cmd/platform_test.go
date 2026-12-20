package cmd

import (
	"bytes"
	"os"
	"path/filepath"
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

// --k8s on a machine that is not the upgrader pod runs the Kubernetes
// path's workstation install, which fails with its own message: the
// inputs it needs.
func TestInstallK8sOutsideThePodRunsTheWorkstationInstall(t *testing.T) {
	t.Setenv(platform.PodVariable, "")
	for _, v := range []string{"STATBUS_SITE_REPO_URL", "STATBUS_SITE_DEPLOY_KEY", "STATBUS_SITE_KNOWN_HOSTS", "STATBUS_GITOPS", "SOPS_AGE_KEY_FILE", "SOPS_AGE_RECIPIENTS", "STATBUS_REGISTRY"} {
		t.Setenv(v, "")
	}
	checkout := t.TempDir()
	oldExe := installExecutable
	installExecutable = func() (string, error) { return filepath.Join(checkout, "sb"), nil }
	t.Cleanup(func() { installExecutable = oldExe })
	if err := os.WriteFile(filepath.Join(checkout, "sb"), nil, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(checkout, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	stderr, err := runWithPlatformFlags(t, "--k8s")
	if err == nil || !strings.Contains(stderr, "sb install --k8s needs, in the environment:\n  STATBUS_SITE_REPO_URL") {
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

// sb k8s holds only what the cluster team runs before the install; the
// install's own steps (render, seal, apply) are not commands, and the
// shared verbs are one command each, on the root.
func TestK8sHoldsOnlyTheWiringWithoutAServerCounterpart(t *testing.T) {
	var names []string
	for _, c := range k8sCmd.Commands() {
		if c.IsAvailableCommand() {
			names = append(names, c.Name())
		}
	}
	if got := strings.Join(names, " "); got != "cluster-setup" {
		t.Fatalf("sb k8s commands = %q, want cluster-setup", got)
	}
}
