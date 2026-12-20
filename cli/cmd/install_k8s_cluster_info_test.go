package cmd

import (
	"errors"
	"strings"
	"testing"
)

// The GitOps tool is the cluster team's choice, and its one home is the
// ConfigMap sb k8s cluster-setup writes in the site's namespace: install
// --k8s takes it from there, and without it names cluster-setup.
func TestGitOpsIsTheClusterTeamsRecord(t *testing.T) {
	recorded := func(v string) func() (map[string]string, error) {
		return func() (map[string]string, error) { return map[string]string{"gitops": v}, nil }
	}
	if got, err := clusterGitOps(recorded("flux")); err != nil || got != "flux" {
		t.Fatalf("recorded flux: %q %v", got, err)
	}
	for name, info := range map[string]func() (map[string]string, error){
		"no ConfigMap": func() (map[string]string, error) { return nil, errors.New("NotFound") },
		"no tool":      recorded(""),
		"unknown tool": recorded("jenkins"),
	} {
		if _, err := clusterGitOps(info); err == nil || !strings.Contains(err.Error(), "sb k8s cluster-setup") {
			t.Fatalf("%s: err %v, want one naming sb k8s cluster-setup", name, err)
		}
	}
}
