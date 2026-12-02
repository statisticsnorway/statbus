package k8s

import (
	"embed"
	"fmt"
	"strconv"
	"strings"
)

// The upgrader's grant in the GitOps tool's namespace (design D5): get and
// patch on exactly the site's GitOps objects, so the upgrader can ask for a
// refresh after each push and end a stuck sync. The site namespace's own
// rights come with the chart (helm/statbus/templates/upgrader-rbac.yaml);
// this one lives in another namespace, so an installer with only namespace
// rights hands it to the cluster administrator.
//
//go:embed grants/*.yaml
var grantFiles embed.FS

// GitOpsNamespace is where each tool keeps the objects the grant names.
func GitOpsNamespace(gitops string) (string, error) {
	switch gitops {
	case "argocd":
		return "argocd", nil
	case "flux":
		return "flux-system", nil
	}
	return "", fmt.Errorf("gitops must be argocd or flux, not %q", gitops)
}

// Grant is the grant for gitops with the site namespace filled in.
func Grant(gitops, siteNamespace string) ([]byte, error) {
	if _, err := GitOpsNamespace(gitops); err != nil {
		return nil, err
	}
	b, err := grantFiles.ReadFile("grants/" + gitops + ".yaml")
	if err != nil {
		return nil, err
	}
	return []byte(strings.ReplaceAll(string(b), "namespace: SITE_NAMESPACE}", "namespace: "+siteNamespace+"}")), nil
}

// CanI answers whether the current credentials may do verb on resource
// (group/resource) in namespace, as `kubectl auth can-i` does.
type CanI func(verb, resource, namespace string) (bool, error)

// GrantAction is what the installer does with the grant.
type GrantAction int

const (
	// GrantApply: the credentials may create the Role and RoleBinding.
	GrantApply GrantAction = iota
	// GrantHandOver: they may not; the grant goes to the cluster
	// administrator as a file.
	GrantHandOver
)

// DecideGrant applies the grant only when every object of it may be
// created (and updated, for a re-run) in the GitOps namespace; a partial
// grant would leave the upgrader with a Role it cannot use.
func DecideGrant(gitops string, can CanI) (GrantAction, error) {
	ns, err := GitOpsNamespace(gitops)
	if err != nil {
		return GrantHandOver, err
	}
	for _, res := range []string{"roles.rbac.authorization.k8s.io", "rolebindings.rbac.authorization.k8s.io"} {
		for _, verb := range []string{"create", "patch"} {
			ok, err := can(verb, res, ns)
			if err != nil {
				return GrantHandOver, fmt.Errorf("can-i %s %s -n %s: %w", verb, res, ns, err)
			}
			if !ok {
				return GrantHandOver, nil
			}
		}
	}
	return GrantApply, nil
}

// ArgoSyncTimeoutKey is Argo CD's global sync operation timeout, in
// ConfigMap argocd-cmd-params-cm (the application controller reads it as
// ARGOCD_APPLICATION_CONTROLLER_SYNC_TIMEOUT; "0" or unset means none).
// Without it a sync that waits on resources that never become healthy runs
// for ever, and only the upgrader's grant (Unstick) ends it.
const ArgoSyncTimeoutKey = "controller.sync.timeout.seconds"

// ArgoSyncTimeoutAdvice reads the value of ArgoSyncTimeoutKey and returns
// what the installer prints: empty when a timeout is set.
func ArgoSyncTimeoutAdvice(value string, readable bool) string {
	const fix = "kubectl -n argocd patch configmap argocd-cmd-params-cm --type merge -p '{\"data\":{\"" + ArgoSyncTimeoutKey + "\":\"3600\"}}'\n" +
		"kubectl -n argocd rollout restart statefulset argocd-application-controller\n" +
		"(3600 s must exceed the site's longest migration; the upgrader waits 20 minutes by default.)"
	if !readable {
		return "Cannot read argocd-cmd-params-cm. Ask the cluster administrator whether " + ArgoSyncTimeoutKey + " is set; if not:\n" + fix
	}
	if n, err := strconv.Atoi(strings.TrimSpace(value)); err == nil && n > 0 {
		return ""
	}
	return "Argo CD has no sync timeout (" + ArgoSyncTimeoutKey + " unset or 0): a sync stuck on an unhealthy resource never ends unless the upgrader's grant lets it end it. Set it:\n" + fix
}
