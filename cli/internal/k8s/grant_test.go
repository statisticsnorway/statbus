package k8s

import (
	"strings"
	"testing"
)

func TestGrantNamesTheSiteNamespace(t *testing.T) {
	for _, g := range []string{"argocd", "flux"} {
		b, err := Grant(g, "site-a")
		if err != nil {
			t.Fatal(err)
		}
		if !strings.Contains(string(b), "{kind: ServiceAccount, name: statbus-upgrader, namespace: site-a}") {
			t.Fatalf("%s grant binds another subject:\n%s", g, b)
		}
	}
	if _, err := Grant("jenkins", "site-a"); err == nil {
		t.Fatal("unknown gitops accepted")
	}
}
