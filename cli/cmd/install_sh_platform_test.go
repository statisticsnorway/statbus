package cmd

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// installShPlatformRun runs the real install.sh with args on a machine
// whose commands are stubs: docker (answers docker info as stopped) when
// docker is set, kubectl (with a current context) when k8s is set, and git
// and curl that fail. answer, when not nil, is what the operator types at
// the terminal (STATBUS_INSTALL_TEST_TTY). It returns the output.
func installShPlatformRun(t *testing.T, docker, k8s bool, answer *string, args ...string) string {
	t.Helper()
	return installShPlatformRunWith(t, nil, docker, k8s, answer, args...)
}

// installShPlatformRunWith is installShPlatformRun with more stub commands,
// name to script body.
func installShPlatformRunWith(t *testing.T, more map[string]string, docker, k8s bool, answer *string, args ...string) string {
	t.Helper()
	home, stubs := t.TempDir(), t.TempDir()
	write := func(name, body string) {
		if err := os.WriteFile(filepath.Join(stubs, name), []byte("#!/bin/sh\n"+body), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	write("git", "exit 1\n")
	write("curl", "exit 1\n")
	if docker {
		write("docker", "echo 'Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?' >&2\nexit 1\n")
	}
	if k8s {
		write("kubectl", "[ \"$1 $2\" = 'config current-context' ] && echo test-cluster && exit 0\nexit 1\n")
	}
	for name, body := range more {
		write(name, body)
	}
	base := installShPathWithout(t, "docker", "kubectl", "sops", "git", "curl")
	cmd := exec.Command("bash", append([]string{thisRepoFile(t, "install.sh")}, args...)...)
	cmd.Dir = home
	cmd.Env = []string{"HOME=" + home, "PATH=" + stubs + string(os.PathListSeparator) + base}
	if answer != nil {
		tty := filepath.Join(t.TempDir(), "tty")
		if err := os.WriteFile(tty, []byte(*answer), 0o600); err != nil {
			t.Fatal(err)
		}
		cmd.Env = append(cmd.Env, "STATBUS_INSTALL_TEST_TTY="+tty)
	}
	out, _ := cmd.CombinedOutput()
	return string(out)
}

const (
	// The server path's first own step: Docker's preflight.
	serverPath = "Docker is installed but its service is not running."
	// The Kubernetes path's first own step: its prerequisites.
	k8sPathKubectl = "Error: kubectl is required but not installed."
	k8sPathSops    = "Error: sops is required but not installed."
)

// install.sh takes --server or --k8s as stated, whatever the machine looks
// like; without one an unattended run takes what the machine looks like
// and stops, naming the flags, when that is both or neither.
func TestInstallShChoosesThePlatform(t *testing.T) {
	for _, c := range []struct {
		name        string
		docker, k8s bool
		args        []string
		want        string
	}{
		{"server detected", true, false, []string{"--non-interactive"}, serverPath},
		{"workstation detected", false, true, []string{"--non-interactive"}, k8sPathSops},
		{"both", true, true, []string{"--non-interactive"}, "This machine looks like both a server (docker on PATH) and a Kubernetes workstation (kubectl with a current context). Say which: run the install command again with --server or --k8s."},
		{"neither", false, false, []string{"--non-interactive"}, "No platform found: no docker on PATH (a server) and no kubectl with a current context (a Kubernetes workstation). Install what the platform needs, or say which: run the install command again with --server or --k8s."},
		{"--server on a workstation", false, true, []string{"--server"}, "Docker is not installed."},
		{"--k8s on a server", true, false, []string{"--k8s"}, k8sPathKubectl},
		{"--server where both", true, true, []string{"--server", "--non-interactive"}, serverPath},
		{"--k8s where both", true, true, []string{"--k8s"}, k8sPathSops},
	} {
		t.Run(c.name, func(t *testing.T) {
			out := installShPlatformRun(t, c.docker, c.k8s, nil, c.args...)
			if !lineHasPrefix(out, c.want) {
				t.Fatalf("install.sh %v printed\n%s\nwant a line starting %q", c.args, out, c.want)
			}
		})
	}
	out := installShPlatformRun(t, false, false, nil, "--server", "--k8s")
	if !lineHasPrefix(out, "Error: --server and --k8s name different platforms; pass one.") {
		t.Fatalf("install.sh --server --k8s printed\n%s", out)
	}
}

// Without a flag, a run with a terminal asks, offering what the machine
// looks like, and takes the answer; Enter takes the offer.
func TestInstallShAsksThePlatform(t *testing.T) {
	const question = "Install StatBus on this server (server), or on Kubernetes from this workstation (k8s)?"
	for _, c := range []struct {
		name        string
		docker, k8s bool
		answer      string
		offer       string
		want        string
	}{
		{"server offered, k8s answered", true, false, "k8s\n", "server", k8sPathKubectl},
		{"server offered, Enter", true, false, "\n", "server", serverPath},
		{"workstation offered, server answered", false, true, "server\n", "k8s", "Docker is not installed."},
		{"nothing offered, a wrong answer then k8s", false, false, "kubernetes\nk8s\n", "", k8sPathKubectl},
		{"nothing offered, no answer", false, false, "", "", "No answer. Say which: run the install command again with --server or --k8s."},
	} {
		t.Run(c.name, func(t *testing.T) {
			out := installShPlatformRun(t, c.docker, c.k8s, &c.answer)
			asked := question + " "
			if c.offer != "" {
				asked = question + " [" + c.offer + "] "
			}
			if !strings.Contains(out, asked) || !lineHasPrefix(out, c.want) {
				t.Fatalf("install.sh answered %q printed\n%s\nwant %q, then a line starting %q", c.answer, out, asked, c.want)
			}
		})
	}
}

// A Kubernetes workstation's --commit install takes ./sb from the commit's
// image with Docker, so on Linux it meets Docker's preflight, as a server
// does: a Docker that does not answer is named before any clone, not met
// later as a failed image pull.
// Elsewhere ./sb's image does not run, and the install says so.
func TestInstallShK8sCommitChecksDocker(t *testing.T) {
	want := "Error: --commit takes ./sb from the commit's published image, a Linux program, with Docker"
	if runtime.GOOS == "linux" {
		want = serverPath
	}
	out := installShPlatformRunWith(t, map[string]string{"sops": "exit 0\n"}, true, true, nil,
		"--k8s", "--commit", "a2e746714ea226ed5792cc994d31b1ca87e079af", "--non-interactive")
	if !lineHasPrefix(out, want) {
		t.Fatalf("install.sh --k8s --commit printed\n%s\nwant a line starting %q", out, want)
	}
}

// lineHasPrefix is whether a line of out starts with prefix, or carries
// it after the question (an answer read from a file shares its line).
func lineHasPrefix(out, prefix string) bool {
	for _, l := range strings.Split(out, "\n") {
		for {
			if strings.HasPrefix(l, prefix) {
				return true
			}
			_, after, ok := strings.Cut(l, "? ")
			if !ok {
				break
			}
			if strings.HasPrefix(after, "[") {
				_, after, _ = strings.Cut(after, "] ")
			}
			l = after
		}
	}
	return false
}
