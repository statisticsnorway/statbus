package k8s

import (
	"errors"
	"strings"
	"testing"
)

func TestDecideGrant(t *testing.T) {
	allow := func(set map[string]bool) CanI {
		return func(verb, res, ns string) (bool, error) { return set[verb+" "+res+" "+ns], nil }
	}
	full := map[string]bool{}
	for _, r := range []string{"roles.rbac.authorization.k8s.io", "rolebindings.rbac.authorization.k8s.io"} {
		for _, v := range []string{"create", "patch"} {
			full[v+" "+r+" argocd"] = true
		}
	}
	if a, err := DecideGrant("argocd", allow(full)); err != nil || a != GrantApply {
		t.Fatalf("full rights in argocd: got %v %v, want apply", a, err)
	}
	// The same rights in argocd do not cover flux-system.
	if a, _ := DecideGrant("flux", allow(full)); a != GrantHandOver {
		t.Fatalf("flux with argocd rights: got %v, want hand over", a)
	}
	partial := map[string]bool{}
	for k, v := range full {
		partial[k] = v
	}
	delete(partial, "create rolebindings.rbac.authorization.k8s.io argocd")
	if a, _ := DecideGrant("argocd", allow(partial)); a != GrantHandOver {
		t.Fatalf("no rolebinding create: got %v, want hand over", a)
	}
	failing := func(string, string, string) (bool, error) { return false, errors.New("no cluster") }
	if a, err := DecideGrant("argocd", failing); err == nil || a != GrantHandOver {
		t.Fatalf("can-i error: got %v %v, want hand over with error", a, err)
	}
	if _, err := DecideGrant("jenkins", allow(full)); err == nil {
		t.Fatal("unknown gitops accepted")
	}
}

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
}

func TestArgoSyncTimeoutAdvice(t *testing.T) {
	if got := ArgoSyncTimeoutAdvice("3600", true); got != "" {
		t.Fatalf("set timeout: got advice %q", got)
	}
	for _, v := range []string{"", "0"} {
		if got := ArgoSyncTimeoutAdvice(v, true); !strings.Contains(got, ArgoSyncTimeoutKey+"\":\"3600") {
			t.Fatalf("value %q: advice lacks the setting: %q", v, got)
		}
	}
	if got := ArgoSyncTimeoutAdvice("", false); !strings.HasPrefix(got, "Cannot read") {
		t.Fatalf("unreadable: %q", got)
	}
}
