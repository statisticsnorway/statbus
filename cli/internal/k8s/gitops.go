package k8s

import (
	"fmt"
	"strings"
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

func (a ArgoCD) Applied(rev string) (bool, string, error) {
	var app struct {
		Status struct {
			Sync struct {
				Status   string `json:"status"`
				Revision string `json:"revision"`
			} `json:"sync"`
			Health struct {
				Status string `json:"status"`
			} `json:"health"`
			OperationState struct {
				Phase      string `json:"phase"`
				SyncResult struct {
					Revision string `json:"revision"`
				} `json:"syncResult"`
			} `json:"operationState"`
		} `json:"status"`
	}
	if err := a.Kube.Get(a.path(), &app); err != nil {
		return false, err.Error(), err
	}
	st := app.Status
	state := fmt.Sprintf("argocd %s rev=%.8s sync=%s health=%s op=%s", a.App, st.Sync.Revision, st.Sync.Status, st.Health.Status, st.OperationState.Phase)
	ok := st.Sync.Revision == rev && st.Sync.Status == "Synced" && st.Health.Status == "Healthy" &&
		st.OperationState.Phase == "Succeeded" && st.OperationState.SyncResult.Revision == rev
	return ok, state, nil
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

type fluxStatus struct {
	Status struct {
		Artifact struct {
			Revision string `json:"revision"`
		} `json:"artifact"`
		LastAttemptedRevision string `json:"lastAttemptedRevision"`
		Conditions            []struct {
			Type, Status, Reason, Message string
		} `json:"conditions"`
		History []struct {
			ChartVersion string `json:"chartVersion"`
			Status       string `json:"status"`
		} `json:"history"`
	} `json:"status"`
}

func (s fluxStatus) ready() (bool, string) {
	for _, c := range s.Status.Conditions {
		if c.Type == "Ready" {
			return c.Status == "True", c.Reason
		}
	}
	return false, "no Ready condition"
}

func (f Flux) Applied(rev string) (bool, string, error) {
	var g, h fluxStatus
	if err := f.Kube.Get(f.gitPath(), &g); err != nil {
		return false, err.Error(), err
	}
	if err := f.Kube.Get(f.hrPath(), &h); err != nil {
		return false, err.Error(), err
	}
	gitRev := g.Status.Artifact.Revision // "main@sha1:<sha>"
	hrReady, reason := h.ready()
	state := fmt.Sprintf("flux git=%s helmrelease ready=%v (%s) attempted=%s", gitRev, hrReady, reason, h.Status.LastAttemptedRevision)
	ok := fluxApplied(gitRev, h.Status.LastAttemptedRevision, rev, hrReady)
	return ok, state, nil
}

// fluxApplied: the GitRepository artifact is "<branch>@sha1:<full sha>"; a
// HelmRelease built from a Git chart records the chart version as
// "<chart version>+<first 12 hex of the commit>.<n>". Both must name rev,
// and the release must be Ready.
func fluxApplied(gitRev, attempted, rev string, ready bool) bool {
	if !ready || len(rev) < 12 {
		return false
	}
	return strings.HasSuffix(gitRev, ":"+rev) && strings.Contains(attempted, "+"+rev[:12]+".")
}

// Unstick has nothing to end with Flux: the HelmRelease does not wait for
// the workloads (disableWait, clustersetup.go), so no commit holds the next.
func (f Flux) Unstick(string) (string, error) { return "", nil }
