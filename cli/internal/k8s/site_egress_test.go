package k8s

import (
	"os"
	"path/filepath"
	"testing"
)

// The egress image joins the image check only when the site switches the
// proxy on, in either YAML form.
func TestEgressProxyEnabledReadsTheSiteValues(t *testing.T) {
	for _, c := range []struct {
		values string
		want   bool
	}{
		{"commitShort: \"a\"\n", false},
		{"egressProxy:\n  enabled: false\n", false},
		{"egressProxy:\n  extraHosts: []\n  enabled: true\nrunning:\n  db: true\n", true},
		{"egressProxy: {enabled: true}\n", true},
		{"other:\n  enabled: true\n", false},
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, ValuesFile), []byte(c.values), 0o644); err != nil {
			t.Fatal(err)
		}
		if got := EgressProxyEnabled(dir); got != c.want {
			t.Errorf("%q: %v, want %v", c.values, got, c.want)
		}
	}
}
