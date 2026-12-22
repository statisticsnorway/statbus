package k8s

import (
	"fmt"
	"time"
)

// ArgoCD drives one Argo CD Application. The upgrader's Role grants get and
// patch on exactly this Application (design D5).
type ArgoCD struct {
	Kube      *Kube
	Namespace string // where Argo CD keeps Applications, usually argocd
	App       string
}

func (a ArgoCD) path() string {
	return fmt.Sprintf("/apis/argoproj.io/v1alpha1/namespaces/%s/applications/%s", a.Namespace, a.App)
}

func (a ArgoCD) Refresh() error {
	return a.Kube.MergePatch(a.path(), map[string]any{"metadata": map[string]any{"annotations": map[string]any{"argocd.argoproj.io/refresh": "normal"}}})
}

// Unstick terminates a sync operation that is still running on a revision
// other than desired, and returns that revision ("" when none was ended).
// Argo CD will not start a new sync (the next commit, such as a rollback's
// revert) while one waits for resources that never become healthy, for
// example a migration hook that never ends (failure test F-i).
func (a ArgoCD) Unstick(desired string) (string, error) {
	var app struct {
		Status struct {
			OperationState struct {
				Phase     string `json:"phase"`
				Operation struct {
					Sync struct {
						Revision string `json:"revision"`
					} `json:"sync"`
				} `json:"operation"`
			} `json:"operationState"`
		} `json:"status"`
	}
	if err := a.Kube.Get(a.path(), &app); err != nil {
		return "", err
	}
	op := app.Status.OperationState
	rev := op.Operation.Sync.Revision
	if op.Phase != "Running" || rev == "" || desired == "" || rev == desired {
		return "", nil
	}
	if err := a.Kube.MergePatch(a.path(), map[string]any{"status": map[string]any{"operationState": map[string]any{"phase": "Terminating"}}}); err != nil {
		return "", err
	}
	return rev, nil
}

// Flux drives a GitRepository and the HelmRelease built from it.
type Flux struct {
	Kube        *Kube
	Namespace   string // where the Flux objects live, usually flux-system
	GitRepo     string
	HelmRelease string
}

func (f Flux) gitPath() string {
	return fmt.Sprintf("/apis/source.toolkit.fluxcd.io/v1/namespaces/%s/gitrepositories/%s", f.Namespace, f.GitRepo)
}

func (f Flux) hrPath() string {
	return fmt.Sprintf("/apis/helm.toolkit.fluxcd.io/v2/namespaces/%s/helmreleases/%s", f.Namespace, f.HelmRelease)
}

func (f Flux) Refresh() error {
	now := time.Now().UTC().Format(time.RFC3339Nano)
	ann := map[string]any{"metadata": map[string]any{"annotations": map[string]any{"reconcile.fluxcd.io/requestedAt": now}}}
	if err := f.Kube.MergePatch(f.gitPath(), ann); err != nil {
		return err
	}
	return f.Kube.MergePatch(f.hrPath(), ann)
}

// Unstick has nothing to end with Flux: the HelmRelease does not wait for
// the workloads (disableWait, clustersetup.go), so no commit holds the next.
func (f Flux) Unstick(string) (string, error) { return "", nil }
