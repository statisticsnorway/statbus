package k8s

import (
	"os"
	"testing"
)

// needTool skips a test whose tool is missing on a developer's machine. On
// the CI runner (GITHUB_ACTIONS) the tool is part of the image, so a
// missing one fails the test: the run then proves the test ran.
func needTool(t *testing.T, have bool, why string) {
	t.Helper()
	if have {
		return
	}
	if os.Getenv("GITHUB_ACTIONS") == "true" {
		t.Fatalf("%s on the CI runner", why)
	}
	t.Skip(why)
}
