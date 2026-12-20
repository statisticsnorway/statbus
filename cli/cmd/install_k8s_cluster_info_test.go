package cmd

import (
	"errors"
	"strings"
	"testing"
)

// The GitOps tool is the cluster team's choice: install --k8s takes it from
// STATBUS_GITOPS, else from what sb k8s cluster-setup recorded in the site's
// namespace, else asks; unattended it refuses naming the setting.
func TestResolveGitOpsTakesTheClusterTeamsChoice(t *testing.T) {
	recorded := func(v string) func() (map[string]string, error) {
		return func() (map[string]string, error) { return map[string]string{"gitops": v}, nil }
	}
	none := func() (map[string]string, error) { return nil, errors.New("NotFound") }
	never := func() (string, error) { t.Fatal("asked although known"); return "", nil }
	for _, c := range []struct {
		name, env string
		info      func() (map[string]string, error)
		ask       func() (string, error)
		want, err string
	}{
		{"the environment", "argocd", recorded("flux"), never, "argocd", ""},
		{"cluster-setup's record", "", recorded("flux"), never, "flux", ""},
		{"asked", "", none, func() (string, error) { return "argocd", nil }, "argocd", ""},
		{"unattended", "", none, nil, "", "STATBUS_GITOPS"},
	} {
		t.Run(c.name, func(t *testing.T) {
			got, err := resolveGitOps(c.env, c.info, c.ask)
			if c.err != "" {
				if err == nil || !strings.Contains(err.Error(), c.err) {
					t.Fatalf("err %v, want one naming %s", err, c.err)
				}
				return
			}
			if err != nil || got != c.want {
				t.Fatalf("got %q %v, want %q", got, err, c.want)
			}
		})
	}
}
