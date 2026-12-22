package k8s

import (
	_ "embed"
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

// sb k8s cluster-setup: what the cluster team applies once per site with
// its own rights, before the StatBus administrator's install.sh --k8s
// (doc/kubernetes-cluster-admin.md). ClusterPlan is the one list of
// objects: the plan shows it, apply applies it, --write writes it and
// --check looks for it, so the four never differ.

// ClusterInput is what the cluster team decides, and what the cluster
// already holds that a step merges with.
type ClusterInput struct {
	GitOps     string // argocd or flux
	Namespace  string // the site's namespace
	RepoURL    string // the site repository, as the cluster reaches it (ssh://...)
	DeployKey  []byte // read-only deploy key on it (private key)
	KnownHosts string // the Git host's key lines
	// Argo CD: the seconds a sync may run before Argo CD ends it
	// (ArgoSyncTimeoutKey), and the value already set ("" when unset).
	SyncTimeout     int
	ArgoSyncTimeout string
	// Argo CD: ssh_known_hosts already in argocd-ssh-known-hosts-cm; its
	// lines are kept.
	ArgoKnownHosts string
	// The Traefik entrypoint postgres on 5432 (k3s's bundled Traefik), for
	// sites that expose PostgreSQL.
	PostgresEntrypoint bool
	// FrontAddresses: the LoadBalancer addresses the cluster gave Traefik,
	// which a namespace-only administrator may not read (ClusterInfo).
	FrontAddresses string
}

// ClusterInfo is the ConfigMap in the site's namespace where cluster-setup
// records the cluster team's choices for the StatBus administrator, who
// reads it with namespace rights only: install --k8s takes the GitOps tool
// (key gitops) and Traefik's addresses (key traefikAddresses) from it.
const ClusterInfo = "statbus-cluster"

// ClusterStep is one object the cluster team applies.
type ClusterStep struct {
	Title     string
	Kind      string
	Namespace string // "" for a cluster-scoped object
	Name      string
	Manifest  []byte // YAML, for kubectl apply -f -
	// Restart, "<kind>/<name>" in Namespace, is rolled out after a changed
	// apply so the workload reads the new value.
	Restart string
}

// Ref names the step's object as the plan and the checks print it.
func (s ClusterStep) Ref() string {
	if s.Namespace == "" {
		return s.Kind + " " + s.Name
	}
	return s.Kind + " " + s.Namespace + "/" + s.Name
}

// Resource is the step's kind as kubectl get names it.
func (s ClusterStep) Resource() string {
	switch s.Kind {
	case "Application":
		return "applications.argoproj.io"
	case "GitRepository":
		return "gitrepositories.source.toolkit.fluxcd.io"
	case "HelmRelease":
		return "helmreleases.helm.toolkit.fluxcd.io"
	case "HelmChartConfig":
		return "helmchartconfigs.helm.cattle.io"
	}
	return strings.ToLower(s.Kind)
}

//go:embed cluster/traefik-postgres-entrypoint.yaml
var traefikPostgresEntrypoint []byte

// SiteAdminAccount is the ServiceAccount whose token is the StatBus
// administrator's kubeconfig: the built-in admin role in the site's
// namespace, nothing outside it.
const SiteAdminAccount = "statbus-site-admin"

// ClusterPlan is every object the cluster team applies for in, in order.
func ClusterPlan(in ClusterInput) ([]ClusterStep, error) {
	toolNS, err := GitOpsNamespace(in.GitOps)
	if err != nil {
		return nil, err
	}
	ns := in.Namespace
	steps := []ClusterStep{
		{Title: "The site's namespace", Kind: "Namespace", Name: ns,
			Manifest: []byte(fmt.Sprintf("apiVersion: v1\nkind: Namespace\nmetadata: {name: %s}\n", ns))},
		{Title: "The cluster team's choices, for the StatBus administrator to read", Kind: "ConfigMap", Namespace: ns, Name: ClusterInfo,
			Manifest: []byte(fmt.Sprintf("apiVersion: v1\nkind: ConfigMap\nmetadata: {name: %s, namespace: %s}\ndata:\n  gitops: %q\n  traefikAddresses: %q\n", ClusterInfo, ns, in.GitOps, in.FrontAddresses))},
		{Title: "The StatBus administrator's account", Kind: "ServiceAccount", Namespace: ns, Name: SiteAdminAccount,
			Manifest: []byte(fmt.Sprintf("apiVersion: v1\nkind: ServiceAccount\nmetadata: {name: %s, namespace: %s}\n", SiteAdminAccount, ns))},
		{Title: "Its rights: the built-in admin role, in this namespace only", Kind: "RoleBinding", Namespace: ns, Name: SiteAdminAccount,
			Manifest: []byte(fmt.Sprintf(`apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: %s, namespace: %s}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: admin}
subjects:
  - {kind: ServiceAccount, name: %s, namespace: %s}
`, SiteAdminAccount, ns, SiteAdminAccount, ns))},
	}
	key := base64.StdEncoding.EncodeToString(in.DeployKey)
	if in.GitOps == "argocd" {
		steps = append(steps,
			ClusterStep{Title: "Argo CD's read access to the site repository (deploy key)", Kind: "Secret", Namespace: toolNS, Name: "repo-statbus-site",
				Manifest: []byte(fmt.Sprintf(`apiVersion: v1
kind: Secret
metadata:
  name: repo-statbus-site
  namespace: argocd
  labels: {argocd.argoproj.io/secret-type: repository}
data:
  type: %s
  url: %s
  sshPrivateKey: %s
`, b64("git"), b64(in.RepoURL), key))},
			ClusterStep{Title: "The Git host's key in Argo CD's known hosts (lines already there are kept)", Kind: "ConfigMap", Namespace: toolNS, Name: "argocd-ssh-known-hosts-cm",
				Manifest: []byte("apiVersion: v1\nkind: ConfigMap\nmetadata: {name: argocd-ssh-known-hosts-cm, namespace: argocd}\ndata:\n  ssh_known_hosts: |\n" +
					indent(mergeLines(in.ArgoKnownHosts, in.KnownHosts), "    "))},
		)
		if JudgeSyncTimeout(in.ArgoSyncTimeout) != "" {
			steps = append(steps, ClusterStep{
				Title: fmt.Sprintf("Argo CD's sync timeout, %d s (then the controller restarts to read it)", in.SyncTimeout),
				Kind:  "ConfigMap", Namespace: toolNS, Name: "argocd-cmd-params-cm",
				Manifest: []byte(fmt.Sprintf("apiVersion: v1\nkind: ConfigMap\nmetadata: {name: argocd-cmd-params-cm, namespace: argocd}\ndata:\n  %s: \"%d\"\n", ArgoSyncTimeoutKey, in.SyncTimeout)),
				Restart:  "statefulset/argocd-application-controller",
			})
		}
		steps = append(steps, ClusterStep{Title: "The Application: the site repository's chart into namespace " + ns, Kind: "Application", Namespace: toolNS, Name: "statbus",
			Manifest: []byte(GitOpsObjects(in.GitOps, ns, in.RepoURL))})
	} else {
		steps = append(steps, ClusterStep{Title: "Flux's read access to the site repository (deploy key, Git host's key)", Kind: "Secret", Namespace: toolNS, Name: "statbus-site-git",
			Manifest: []byte(fmt.Sprintf(`apiVersion: v1
kind: Secret
metadata: {name: statbus-site-git, namespace: flux-system}
data:
  identity: %s
  known_hosts: %s
`, key, b64(in.KnownHosts)))})
		repo, release, _ := strings.Cut(GitOpsObjects(in.GitOps, ns, in.RepoURL), "---\n")
		steps = append(steps,
			ClusterStep{Title: "The GitRepository: the site repository", Kind: "GitRepository", Namespace: toolNS, Name: "statbus-site", Manifest: []byte(repo)},
			ClusterStep{Title: "The HelmRelease: its chart into namespace " + ns, Kind: "HelmRelease", Namespace: toolNS, Name: "statbus", Manifest: []byte(release)})
	}
	grant, err := Grant(in.GitOps, ns)
	if err != nil {
		return nil, err
	}
	role, binding, _ := strings.Cut(string(grant), "---\n")
	roleName := "statbus-upgrader-app"
	if in.GitOps == "flux" {
		roleName = "statbus-upgrader-flux"
	}
	steps = append(steps,
		ClusterStep{Title: "The upgrader's grant: get and patch on exactly the site's GitOps objects", Kind: "Role", Namespace: toolNS, Name: roleName, Manifest: []byte(role)},
		ClusterStep{Title: "The grant's binding to the upgrader's account", Kind: "RoleBinding", Namespace: toolNS, Name: roleName, Manifest: []byte(binding)})
	if in.PostgresEntrypoint {
		steps = append(steps, ClusterStep{Title: "Traefik's postgres entrypoint on 5432 (k3s's bundled Traefik)", Kind: "HelmChartConfig", Namespace: "kube-system", Name: "traefik",
			Manifest: traefikPostgresEntrypoint})
	}
	return steps, nil
}

// GitOpsObjects are the GitOps tool's objects for the site, in its
// namespace: the application that renders the site repository's chart
// with its values into the site's namespace (Flux: and the repository).
func GitOpsObjects(gitops, ns, repoURL string) string {
	if gitops == "argocd" {
		return fmt.Sprintf(`apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: statbus, namespace: argocd}
spec:
  project: default
  destination: {server: https://kubernetes.default.svc, namespace: %s}
  source:
    repoURL: %s
    targetRevision: main
    path: chart
    helm: {releaseName: statbus, valueFiles: [../values-site.yaml]}
  syncPolicy: {automated: {prune: false, selfHeal: true}}
`, ns, repoURL)
	}
	// disableWait: Flux applies a commit and is then ready for the next one. By
	// default it holds a commit until every workload is ready, so a stop
	// committed after a version that never gets ready waited out the 20 min
	// timeout (0xx0e8). Whether the workloads run is judged by the upgrader,
	// from the workloads (GitRuntime.waitRunning).
	return fmt.Sprintf(`apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata: {name: statbus-site, namespace: flux-system}
spec:
  interval: 1m
  url: %s
  ref: {branch: main}
  secretRef: {name: statbus-site-git}
---
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata: {name: statbus, namespace: flux-system}
spec:
  interval: 5m
  releaseName: statbus
  targetNamespace: %s
  timeout: 20m
  install: {disableWait: true}
  upgrade: {disableWait: true}
  chart:
    spec:
      chart: ./chart
      sourceRef: {kind: GitRepository, name: statbus-site}
      valuesFiles: [./values-site.yaml]
      reconcileStrategy: Revision
`, repoURL, ns)
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func indent(s, pre string) string {
	var b strings.Builder
	for _, l := range strings.Split(strings.TrimRight(s, "\n"), "\n") {
		b.WriteString(pre + l + "\n")
	}
	return b.String()
}

// mergeLines is have's lines, then add's lines not already there.
func mergeLines(have, add string) string {
	var out []string
	seen := map[string]bool{}
	for _, l := range strings.Split(have+"\n"+add, "\n") {
		l = strings.TrimSpace(l)
		if l != "" && !seen[l] {
			seen[l] = true
			out = append(out, l)
		}
	}
	return strings.Join(out, "\n") + "\n"
}

// WriteClusterYAML writes each step's manifest to dir, numbered in apply
// order, and README.txt with the order and what follows an apply: the
// same objects sb k8s cluster-setup applies, for kubectl, a UI's Import
// YAML or the team's own GitOps repository.
func WriteClusterYAML(dir string, steps []ClusterStep) error {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	var readme strings.Builder
	readme.WriteString("StatBus cluster setup (sb k8s cluster-setup --write): apply these in order,\n" +
		"with kubectl apply -f <file>, a UI's Import YAML or your own GitOps repository.\n" +
		"Files holding a Secret carry the deploy key: keep them out of unencrypted Git.\n\n")
	for i, s := range steps {
		name := fmt.Sprintf("%02d-%s-%s.yaml", i+1, strings.ToLower(s.Kind), s.Name)
		head := "# " + s.Title + "\n"
		if err := os.WriteFile(filepath.Join(dir, name), append([]byte(head), s.Manifest...), 0600); err != nil {
			return err
		}
		fmt.Fprintf(&readme, "%s  %s\n", name, s.Title)
		if s.Restart != "" {
			fmt.Fprintf(&readme, "    then: kubectl -n %s rollout restart %s\n", s.Namespace, s.Restart)
		}
	}
	readme.WriteString("\nThen run sb k8s cluster-setup --check and send back the file it writes.\n")
	return os.WriteFile(filepath.Join(dir, "README.txt"), []byte(readme.String()), 0600)
}

// MissingObjects names each step whose object exists reports absent or
// cannot read.
func MissingObjects(steps []ClusterStep, exists func(ClusterStep) (bool, error)) []string {
	var missing []string
	for _, s := range steps {
		ok, err := exists(s)
		switch {
		case err != nil:
			missing = append(missing, s.Ref()+" (cannot read: "+err.Error()+")")
		case !ok:
			missing = append(missing, s.Ref())
		}
	}
	return missing
}

// JudgeSyncTimeout is the fault in Argo CD's sync timeout value, "" when
// one is set.
func JudgeSyncTimeout(value string) string {
	if n, err := strconv.Atoi(strings.TrimSpace(value)); err == nil && n > 0 {
		return ""
	}
	return "Argo CD has no sync timeout (" + ArgoSyncTimeoutKey + " in argocd-cmd-params-cm is unset or 0): a sync stuck on an unhealthy resource never ends"
}

// StorageResult is what the storage probe found for a StorageClass.
type StorageResult struct {
	Shares       bool   // two pods on one node mount one ReadWriteOnce volume
	EnforcesSize bool   // the volume's file system is the claim's size
	Fault        string // "" unless StatBus cannot run on the class
}

var dfKiB = regexp.MustCompile(`writer: df-kib (\d+)`)

// JudgeStorage reads StorageProbeScript's output from the writer and
// reader pods, for a claim the class bound at capacityKiB. StatBus's
// upgrader mounts the db's volumes beside the db on one node, so a class
// that does not share them cannot run it; one that does not enforce sizes
// can, with one disk-full shared by every volume.
func JudgeStorage(class, out string, capacityKiB int64) StorageResult {
	var r StorageResult
	r.Shares = strings.Contains(out, "reader: shared")
	if m := dfKiB.FindStringSubmatch(out); m != nil {
		n, _ := strconv.ParseInt(m[1], 10, 64)
		r.EnforcesSize = n > 0 && n <= capacityKiB*5/4
	}
	if !r.Shares {
		r.Fault = fmt.Sprintf("StorageClass %s: a second pod on the same node cannot mount a ReadWriteOnce volume the first holds; StatBus's upgrader mounts the db's volumes beside it. Name a class that can in db.storageClass", class)
	}
	return r
}

// StorageProbeWriter writes the marker the reader looks for and prints
// the volume's file system size.
const StorageProbeWriter = `echo statbus-share > /v/marker && echo "writer: df-kib $(df -k /v | awk 'NR==2 {print $2}')" && sleep 300`

// StorageProbeReader runs on the writer's node while the writer holds the
// volume.
const StorageProbeReader = `if [ "$(cat /v/marker 2>/dev/null)" = statbus-share ]; then echo "reader: shared"; else echo "reader: not-shared"; fi`

// SignalProbe signals one process from another in one container, as
// PostgreSQL's processes do; the AppArmor profile of an older containerd
// denies it (helm/statbus/values.yaml, appArmorProfiles).
const SignalProbe = `sleep 60 & p=$!; if kill -TERM $p 2>/dev/null; then echo signal-ok; else echo signal-denied; fi`

// JudgeSignal is the fault in SignalProbe's output, "" when the signal
// went through.
func JudgeSignal(out string) string {
	if strings.Contains(out, "signal-ok") {
		return ""
	}
	return "AppArmor denies one process signalling another in a container (PostgreSQL needs it): update the node's containerd to 2.3.8 or 2.4.3, or later (k3s v1.37.4+k3s1 or later)"
}

// VolumeShareFault is what install.sh --k8s says when the upgrader pod's
// events show it cannot attach the db's volumes: "" when they do not.
func VolumeShareFault(events, class string) string {
	// Multi-Attach: the volume is attached to another node. Resource busy:
	// the driver cannot mount the device read-only beside its read-write
	// mount on one node (Hetzner CSI).
	if !strings.Contains(events, "Multi-Attach error") && !strings.Contains(events, "FailedAttachVolume") && !strings.Contains(events, "Resource busy") {
		return ""
	}
	if class == "" {
		class = "(the cluster's default)"
	}
	return fmt.Sprintf("the statbus-upgrader pod cannot mount the db's volumes: StorageClass %s does not let two pods on one node share a ReadWriteOnce volume. Set db.storageClass in values-site.yaml to a class that does (sb k8s cluster-setup --check tests one)", class)
}

// SendBack is the filled checklist the cluster team returns to the
// StatBus administrator, with the kubeconfig beside it.
type SendBack struct {
	GitOps, Namespace  string
	Kubeconfig         string // file name of the StatBus administrator's kubeconfig
	SyncTimeout        string // Argo CD: seconds
	APIAddresses       string // the Kube API's addresses and port (egressProxy)
	PostgresEntrypoint bool
	StorageClass       string
	Storage            StorageResult
	SignalFault        string
	Missing            []string
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

// Markdown is the checklist of doc/kubernetes-cluster-admin.md, filled.
func (c SendBack) Markdown() string {
	pg := "not needed"
	if c.PostgresEntrypoint {
		pg = "yes"
	}
	var b strings.Builder
	fmt.Fprintf(&b, "# StatBus cluster setup: send this back with %s\n\n", c.Kubeconfig)
	b.WriteString("| Item | Value |\n|------|-------|\n")
	fmt.Fprintf(&b, "| Namespace | %s |\n", c.Namespace)
	fmt.Fprintf(&b, "| kubeconfig for the StatBus administrator | %s |\n", c.Kubeconfig)
	fmt.Fprintf(&b, "| GitOps tool | %s |\n", c.GitOps)
	fmt.Fprintf(&b, "| GitOps objects, credentials and upgrader grant applied | %s |\n", yesNo(len(c.Missing) == 0))
	if c.GitOps == "argocd" {
		fmt.Fprintf(&b, "| Argo CD sync timeout | %s |\n", c.SyncTimeout)
	}
	fmt.Fprintf(&b, "| Traefik postgres entrypoint | %s |\n", pg)
	fmt.Fprintf(&b, "| Kube API addresses and port | %s |\n", c.APIAddresses)
	fmt.Fprintf(&b, "| StorageClass | %s |\n", c.StorageClass)
	fmt.Fprintf(&b, "| StorageClass shares a volume between pods on one node | %s |\n", yesNo(c.Storage.Shares))
	fmt.Fprintf(&b, "| StorageClass enforces sizes | %s |\n", yesNo(c.Storage.EnforcesSize))
	fmt.Fprintf(&b, "| AppArmor signal denials | %s |\n", yesNo(c.SignalFault != ""))
	b.WriteString("| Registry mirror host, pull credentials, CA (by hand, doc/kubernetes-cluster-admin.md) | |\n")
	if len(c.Missing) > 0 {
		b.WriteString("\nMissing:\n")
		for _, m := range c.Missing {
			b.WriteString("- " + m + "\n")
		}
	}
	return b.String()
}

// Kubeconfig is the StatBus administrator's kubeconfig: token for
// SiteAdminAccount, in namespace ns, at server with CA data ca (base64).
func Kubeconfig(server, ca, token, ns string) string {
	return fmt.Sprintf(`apiVersion: v1
kind: Config
clusters:
  - name: site
    cluster: {server: %q, certificate-authority-data: %q}
users:
  - name: %s
    user: {token: %q}
contexts:
  - name: statbus
    context: {cluster: site, user: %s, namespace: %q}
current-context: statbus
`, server, ca, SiteAdminAccount, token, SiteAdminAccount, ns)
}
