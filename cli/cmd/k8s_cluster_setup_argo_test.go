package cmd

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The cluster team's Argo CD settings are read before cluster-setup plans:
// only a ConfigMap the cluster does not have counts as unset. Any other
// failed read stops the run naming kubectl's words, so a dropped tunnel or a
// refused connection never plans a change to their sync timeout or known
// hosts (h1dzn7: a run whose reads failed planned the timeout and restarted
// Argo CD's controller).
func TestArgoSettingsReadOnlyNotFoundIsUnset(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	fake := func(script string) {
		if err := os.WriteFile(filepath.Join(dir, "kubectl"), []byte("#!/bin/sh\n"+script), 0o755); err != nil {
			t.Fatal(err)
		}
	}

	fake("case \"$*\" in\n  *cmd-params-cm*) echo 3600 ;;\n  *known-hosts-cm*) echo 'git.example.org ssh-ed25519 AAAA' ;;\nesac\n")
	timeout, hosts, err := argoSettings()
	if err != nil || timeout != "3600" || hosts != "git.example.org ssh-ed25519 AAAA" {
		t.Fatalf("set: %q %q %v", timeout, hosts, err)
	}

	fake("echo 'Error from server (NotFound): configmaps \"x\" not found' >&2; exit 1\n")
	timeout, hosts, err = argoSettings()
	if err != nil || timeout != "" || hosts != "" {
		t.Fatalf("absent: %q %q %v, want both unset and no error", timeout, hosts, err)
	}

	fake("echo 'The connection to the server 127.0.0.1:16443 was refused - did you specify the right host or port?' >&2; exit 1\n")
	if _, _, err = argoSettings(); err == nil || !strings.Contains(err.Error(), "was refused") {
		t.Fatalf("unreachable: %v, want an error naming kubectl's words", err)
	}
}
