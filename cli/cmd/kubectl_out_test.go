package cmd

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// A failed kubectl's own words reach the operator: kubectlOut's error
// carries kubectl's stderr, and stays an *exec.ExitError underneath for
// callers that judge it (clusterNotFound).
func TestKubectlOutErrorCarriesKubectlsStderr(t *testing.T) {
	dir := t.TempDir()
	fake := "#!/bin/sh\necho 'error: failed to create token: serviceaccounts \"statbus-site-admin\" not found' >&2\nexit 1\n"
	if err := os.WriteFile(filepath.Join(dir, "kubectl"), []byte(fake), 0755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	_, err := kubectlOut("-n", "statbus", "create", "token", "statbus-site-admin")
	if err == nil || !strings.Contains(err.Error(), `serviceaccounts "statbus-site-admin" not found`) {
		t.Fatalf("err %v, want kubectl's stderr in it", err)
	}
	var ee *exec.ExitError
	if !errors.As(err, &ee) {
		t.Fatalf("err %T is no longer an *exec.ExitError underneath", err)
	}
}
