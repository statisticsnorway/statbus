//go:build linux || darwin

package cmd

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/creack/pty"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// bothPlatformsHere makes this process's machine look like both a server
// (docker on PATH) and a Kubernetes workstation (kubectl with a current
// context), as bird's manual-box workstation did (2026-12-20).
func bothPlatformsHere(t *testing.T) {
	t.Helper()
	bin := t.TempDir()
	for _, p := range []string{"docker", "kubectl"} {
		if err := os.WriteFile(filepath.Join(bin, p), []byte("#!/bin/sh\n"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	kc := filepath.Join(t.TempDir(), "config")
	if err := os.WriteFile(kc, []byte("current-context: statbus\n"), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	t.Setenv("KUBECONFIG", kc)
	t.Setenv(platform.PodVariable, "")
	platform.Force("")
	t.Cleanup(func() { platform.Force("") })
}

// On a machine that looks like both, an interactive ./sb install asks the
// platform question, as install.sh does, and takes the answer's path.
func TestInstallAsksThePlatformWhenBothLookRight(t *testing.T) {
	bothPlatformsHere(t)
	master, terminal, err := pty.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	defer terminal.Close()
	oldStdin, oldStdout, oldNI, oldTerm := os.Stdin, os.Stdout, nonInteractive, stdinIsTerminal
	os.Stdin, os.Stdout, nonInteractive = terminal, terminal, false
	stdinIsTerminal = func() bool { return true }
	took := ""
	oldK8s, oldServer := installK8sPath, installServerPath
	installK8sPath = func() error { took = "k8s"; return nil }
	installServerPath = func() error { took = "server"; return nil }
	t.Cleanup(func() {
		os.Stdin, os.Stdout, nonInteractive, stdinIsTerminal = oldStdin, oldStdout, oldNI, oldTerm
		installK8sPath, installServerPath = oldK8s, oldServer
	})

	seen := make(chan string, 1)
	go func() {
		r := bufio.NewReader(master)
		var b strings.Builder
		for {
			c, err := r.ReadByte()
			if err != nil {
				seen <- b.String()
				return
			}
			b.WriteByte(c)
			if strings.HasSuffix(b.String(), "Platform (server/k8s): ") {
				_, _ = master.Write([]byte("k8s\n"))
				seen <- b.String()
				return
			}
		}
	}()
	done := make(chan error, 1)
	go func() { done <- installCmd.RunE(installCmd, nil) }()
	select {
	case out := <-seen:
		if !strings.Contains(out, "Platform (server/k8s): ") {
			t.Fatalf("no platform question; the terminal showed:\n%s", out)
		}
	case err := <-done:
		t.Fatalf("install returned before asking the platform: %v", err)
	case <-time.After(10 * time.Second):
		t.Fatal("no platform question within 10 s")
	}
	if err := <-done; err != nil || took != "k8s" {
		t.Fatalf("after answering k8s: path %q, err %v", took, err)
	}
	if platform.ForcedFlag() != "--k8s" {
		t.Fatalf("the answer is the process's platform for later commands: ForcedFlag %q", platform.ForcedFlag())
	}
}

// Non-interactively the ambiguity stays an error naming the flags.
func TestInstallNonInteractiveRefusesBothNamingTheFlags(t *testing.T) {
	bothPlatformsHere(t)
	oldNI, oldTerm := nonInteractive, stdinIsTerminal
	nonInteractive, stdinIsTerminal = true, func() bool { return true }
	t.Cleanup(func() { nonInteractive, stdinIsTerminal = oldNI, oldTerm })
	err := installCmd.RunE(installCmd, nil)
	if err == nil || !strings.Contains(err.Error(), "--server or --k8s") {
		t.Fatalf("err %v, want the --server or --k8s refusal", err)
	}
}
