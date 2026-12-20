package k8s

import (
	"embed"
	"fmt"
	"strings"
)

// The upgrader's grant in the GitOps tool's namespace (design D5): get and
// patch on exactly the site's GitOps objects, so the upgrader can ask for a
// refresh after each push and end a stuck sync. The site namespace's own
// rights come with the chart (helm/statbus/templates/upgrader-rbac.yaml);
// this one lives in another namespace, so the cluster team applies it with
// sb k8s cluster-setup (ClusterPlan).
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

// ArgoSyncTimeoutKey is Argo CD's global sync operation timeout, in
// ConfigMap argocd-cmd-params-cm (the application controller reads it as
// ARGOCD_APPLICATION_CONTROLLER_SYNC_TIMEOUT; "0" or unset means none).
// Without it a sync that waits on resources that never become healthy runs
// for ever, and only the upgrader's grant (Unstick) ends it.
const ArgoSyncTimeoutKey = "controller.sync.timeout.seconds"
