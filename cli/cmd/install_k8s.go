package cmd

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/k8s"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// k8sSite is what sb install --k8s needs from a workstation, read from the
// environment (doc/kubernetes-install.md, Install): the same names
// ops/k8s/site-up.sh and install.sh --k8s pass on.
type k8sSite struct {
	RepoURL    string // STATBUS_SITE_REPO_URL: the site repository as the cluster reaches it (ssh://...)
	DeployKey  string // STATBUS_SITE_DEPLOY_KEY: private key file with write access to it
	KnownHosts string // STATBUS_SITE_KNOWN_HOSTS: known_hosts file holding the Git host's key
	PushURL    string // STATBUS_SITE_PUSH_URL: where this machine pushes (default RepoURL)
	RepoDir    string // STATBUS_K8S_SITE_REPO: the local clone (default <checkout>-repo)
	Age        string // SOPS_AGE_RECIPIENTS: age recipient for a new site repository
	GitOps     string // STATBUS_GITOPS: argocd or flux
	Namespace  string // STATBUS_K8S_NAMESPACE: the site's namespace (default statbus)
	// A site registry mirror (doc/kubernetes-install.md, Registry mirror):
	// STATBUS_REGISTRY, STATBUS_DOCKERHUB_REGISTRY, the pull secret's
	// STATBUS_REGISTRY_USER/PASSWORD and STATBUS_REGISTRY_CA. Unset: ghcr.io
	// and Docker Hub.
	Registry, DockerHubRegistry, RegistryUser, RegistryPassword, RegistryCA string
}

// readK8sSite reads the inputs for the checkout at projDir, naming every
// missing one at once.
func readK8sSite(projDir string, getenv func(string) string) (k8sSite, error) {
	s := k8sSite{
		RepoURL:           getenv("STATBUS_SITE_REPO_URL"),
		DeployKey:         getenv("STATBUS_SITE_DEPLOY_KEY"),
		KnownHosts:        getenv("STATBUS_SITE_KNOWN_HOSTS"),
		PushURL:           getenv("STATBUS_SITE_PUSH_URL"),
		RepoDir:           getenv("STATBUS_K8S_SITE_REPO"),
		Age:               getenv("SOPS_AGE_RECIPIENTS"),
		GitOps:            getenv("STATBUS_GITOPS"),
		Namespace:         getenv("STATBUS_K8S_NAMESPACE"),
		Registry:          getenv("STATBUS_REGISTRY"),
		DockerHubRegistry: getenv("STATBUS_DOCKERHUB_REGISTRY"),
		RegistryUser:      getenv("STATBUS_REGISTRY_USER"),
		RegistryPassword:  getenv("STATBUS_REGISTRY_PASSWORD"),
		RegistryCA:        getenv("STATBUS_REGISTRY_CA"),
	}
	if s.PushURL == "" {
		s.PushURL = s.RepoURL
	}
	if s.RepoDir == "" {
		s.RepoDir = projDir + "-repo"
	}
	if s.Namespace == "" {
		s.Namespace = "statbus"
	}
	var missing []string
	for _, r := range []struct{ name, value string }{
		{"STATBUS_SITE_REPO_URL (the site repository's ssh URL, as the cluster reaches it)", s.RepoURL},
		{"STATBUS_SITE_DEPLOY_KEY (a private key file with write access to it)", s.DeployKey},
		{"STATBUS_SITE_KNOWN_HOSTS (a known_hosts file with its host's key)", s.KnownHosts},
		{"STATBUS_GITOPS (argocd or flux)", s.GitOps},
		{"SOPS_AGE_KEY_FILE (the age key that decrypts the site's Secrets)", getenv("SOPS_AGE_KEY_FILE")},
	} {
		if r.value == "" {
			missing = append(missing, r.name)
		}
	}
	if s.Age == "" {
		if _, err := k8s.SiteRecipient(s.RepoDir); err != nil {
			missing = append(missing, "SOPS_AGE_RECIPIENTS (the age public key the Secrets are sealed for; a new site repository has none yet)")
		}
	}
	if s.Registry != "" && (s.DockerHubRegistry == "" || s.RegistryUser == "" || s.RegistryPassword == "") {
		missing = append(missing, "STATBUS_DOCKERHUB_REGISTRY, STATBUS_REGISTRY_USER and STATBUS_REGISTRY_PASSWORD (with STATBUS_REGISTRY)")
	}
	if len(missing) > 0 {
		return s, fmt.Errorf("sb install --k8s needs, in the environment:\n  %s\n(doc/kubernetes-install.md, Install)", strings.Join(missing, "\n  "))
	}
	if _, err := k8s.GitOpsNamespace(s.GitOps); err != nil {
		return s, fmt.Errorf("STATBUS_GITOPS: %w", err)
	}
	return s, nil
}

// writeSiteValues writes the values of the site repository at repo that
// come from the workstation's inputs, replacing earlier ones, so a rerun
// follows them: the upgrader's site repository, GitOps tool and the site's
// URL, and the registry mirror's values when there is one.
func writeSiteValues(repo string, s k8sSite, siteURL string) error {
	path := filepath.Join(repo, k8s.ValuesFile)
	data, err := os.ReadFile(path)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	var kept []string
	inUpgrader := false
	for _, l := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
		if inUpgrader && strings.HasPrefix(l, "  ") {
			continue
		}
		inUpgrader = strings.HasPrefix(l, "upgrader:")
		if inUpgrader || l == "" && len(kept) == 0 {
			continue
		}
		key, _, _ := strings.Cut(l, ":")
		switch key {
		case "registry", "dockerHubRegistry", "imagePullSecrets", "registryCA":
			continue
		}
		kept = append(kept, l)
	}
	kept = append(kept, "upgrader:",
		fmt.Sprintf("  repo: %q", s.RepoURL),
		fmt.Sprintf("  gitops: %q", s.GitOps),
		fmt.Sprintf("  siteURL: %q", siteURL))
	if s.Registry != "" {
		kept = append(kept,
			fmt.Sprintf("registry: %q", s.Registry),
			fmt.Sprintf("dockerHubRegistry: %q", s.DockerHubRegistry),
			"imagePullSecrets: [statbus-registry]")
		if s.RegistryCA != "" {
			kept = append(kept, "registryCA: statbus-registry-ca")
		}
	}
	return os.WriteFile(path, []byte(strings.Join(kept, "\n")+"\n"), 0644)
}

// gitopsObjects are the GitOps tool's objects for the site, in its
// namespace: the application that renders the site repository's chart
// with its values into the site's namespace (Flux: and the repository).
func gitopsObjects(s k8sSite) string {
	if s.GitOps == "argocd" {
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
`, s.Namespace, s.RepoURL)
	}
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
  chart:
    spec:
      chart: ./chart
      sourceRef: {kind: GitRepository, name: statbus-site}
      valuesFiles: [./values-site.yaml]
      reconcileStrategy: Revision
`, s.RepoURL, s.Namespace)
}

// k8sStep prints a step's heading, as the operator reads the install.
func k8sStep(format string, a ...any) { fmt.Printf("\n== "+format+"\n", a...) }

// kubectl runs kubectl with args against the current context, its output
// to the operator's terminal; stdin, when given, feeds it.
func kubectl(stdin []byte, args ...string) error {
	c := exec.Command("kubectl", args...)
	c.Stdout, c.Stderr = os.Stdout, os.Stderr
	if stdin != nil {
		c.Stdin = bytes.NewReader(stdin)
	}
	if err := c.Run(); err != nil {
		return fmt.Errorf("kubectl %s: %w", strings.Join(args, " "), err)
	}
	return nil
}

// kubectlOut runs kubectl with args and returns its trimmed output.
func kubectlOut(args ...string) (string, error) {
	out, err := exec.Command("kubectl", args...).Output()
	return strings.TrimSpace(string(out)), err
}

// kubectlCreate is kubectl create <args> rendered client side and applied,
// so a rerun updates what an earlier one created.
func kubectlCreate(args ...string) error {
	manifest, err := exec.Command("kubectl", append(append([]string{"create"}, args...), "--dry-run=client", "-o", "yaml")...).Output()
	if err != nil {
		return fmt.Errorf("kubectl create %s: %w", strings.Join(args, " "), err)
	}
	return kubectl(manifest, "apply", "-f", "-")
}

// siteGit runs git in the site repository's local copy dir, its output to
// the operator's terminal, reaching the Git host with the deploy key
// (gitSSHCommand).
func siteGit(dir, sshCommand string, args ...string) error {
	c := exec.Command("git", args...)
	c.Dir, c.Stdout, c.Stderr = dir, os.Stdout, os.Stderr
	c.Env = append(os.Environ(), "GIT_SSH_COMMAND="+sshCommand)
	if err := c.Run(); err != nil {
		return fmt.Errorf("git %s: %w", strings.Join(args, " "), err)
	}
	return nil
}

// gitOut runs git in dir and returns its trimmed output.
func gitOut(dir string, args ...string) (string, error) {
	c := exec.Command("git", args...)
	c.Dir = dir
	out, err := c.Output()
	return strings.TrimSpace(string(out)), err
}

// installKubernetes is sb install's Kubernetes path: in the
// statbus-upgrader pod, the site's host, it installs StatBus there
// (runK8sInstall), as on a server; elsewhere it is the workstation's
// install, which deploys the site and waits for the pod's.
func installKubernetes() error {
	c, err := platform.Current()
	if err != nil {
		return err
	}
	if c.InPod {
		return runK8sInstall()
	}
	return runK8sWorkstationInstall()
}

// runK8sWorkstationInstall is sb install for Kubernetes from a workstation
// with kubectl: the steps of doc/kubernetes-install.md, Install, each the
// command an operator would run, and each rerun-safe, so running it again
// finishes or follows a changed input. It ends when the statbus-upgrader
// pod reports the checkout's version installed.
func runK8sWorkstationInstall() error {
	projDir, err := installProjectDir()
	if err != nil {
		return err
	}
	s, err := readK8sSite(projDir, os.Getenv)
	if err != nil {
		return err
	}

	k8sStep("Site repository %s", s.RepoDir)
	git := func(args ...string) error { return siteGit(s.RepoDir, gitSSHCommand(s), args...) }
	if _, err := os.Stat(filepath.Join(s.RepoDir, ".git")); os.IsNotExist(err) {
		if err := siteGit("", gitSSHCommand(s), "init", "-q", "-b", "main", s.RepoDir); err != nil {
			return err
		}
		if err := git("remote", "add", "origin", s.PushURL); err != nil {
			return err
		}
	}
	if err := git("remote", "set-url", "origin", s.PushURL); err != nil {
		return err
	}
	// The upgrader commits to the site repository too: the install builds
	// on what it pushed. A new local copy of a repository with history
	// checks that history out first (git refuses when files already in
	// the copy would be overwritten, naming them).
	if err := git("fetch", "-q", "origin"); err != nil {
		return err
	}
	_, remoteErr := gitOut(s.RepoDir, "rev-parse", "-q", "--verify", "origin/main")
	hasRemote := remoteErr == nil
	if _, err := gitOut(s.RepoDir, "rev-parse", "-q", "--verify", "HEAD"); err != nil && hasRemote {
		if err := git("checkout", "-q", "-B", "main", "origin/main"); err != nil {
			return err
		}
	} else if hasRemote {
		// The local copy builds on what the upgrader pushed since (its
		// sealed settings among it): this machine's own edits are
		// committed and replayed onto it. Edits that collide with the
		// upgrader's stop the install, the local copy as it was.
		committer := []string{"-c", "user.name=StatBus installer", "-c", "user.email=install@statbus"}
		if out, _ := gitOut(s.RepoDir, "status", "--porcelain"); out != "" {
			if err := git("add", "-A"); err != nil {
				return err
			}
			if err := git(append(committer, "commit", "-q", "-m", "Operator's edits")...); err != nil {
				return err
			}
		}
		if err := git(append(committer, "rebase", "-q", "origin/main")...); err != nil {
			_ = git("rebase", "--abort")
			return fmt.Errorf("the local copy %s has edits that collide with what the upgrader pushed to the site repository; reconcile them there (git rebase origin/main), then run the install again: %w", s.RepoDir, err)
		}
	}
	// A live site (its statbus-upgrader in the namespace) runs the version
	// its site repository names; the upgrader moves it on. Installing this
	// checkout's version over it would be a downgrade or an upgrade outside
	// the upgrader: the install installs the live site's own version. A
	// site removed from the cluster is installed afresh at this checkout's
	// version, from this workstation's settings.
	_, upgraderErr := kubectlOut("-n", s.Namespace, "get", "deployment", "statbus-upgrader")
	if live := upgraderErr == nil && hasRemote; live {
		running, _ := gitOut(s.RepoDir, "show", "origin/main:"+k8s.ValuesFile)
		head, _ := gitOut(projDir, "rev-parse", "HEAD")
		if v := commitShortOf(running); v != "" && !strings.HasPrefix(head, v) {
			return fmt.Errorf("the site runs %s (commitShort in its site repository), and this checkout is %.8s: install the site's version (install.sh --k8s --version or --commit naming %s); upgrades go through the upgrader (sb upgrade)", v, head, v)
		}
		// A live site's settings live in the upgrader pod's checkout,
		// the site's one home of them, sealed into the site repository at
		// each change (skjn5m): the install takes them from there, never
		// from this workstation's older copies. They are read from the
		// fetched origin/main, what the upgrader last pushed; the local
		// copy's own edits stay and are rebased onto it below.
		took, err := k8s.TakeSiteFiles(s.RepoDir, "origin/main", projDir)
		if err != nil {
			return fmt.Errorf("take the site's files from the site repository %s: %w", s.RepoDir, err)
		}
		if took {
			fmt.Println("The site's settings: taken from the site repository (the upgrader pod's checkout).")
		}
	}

	if err := makeK8sSettings(projDir); err != nil {
		return err
	}
	version, err := k8s.EnvCommitShort(projDir)
	if err != nil {
		return err
	}
	head, err := gitOut(projDir, "rev-parse", "HEAD")
	if err != nil || !strings.HasPrefix(head, version) {
		return fmt.Errorf("the checkout %s is at %.9s, not its version %s: the chart and ./sb it seals must be that version's", projDir, head, version)
	}
	siteURL, err := envValue(projDir, "STATBUS_URL")
	if err != nil {
		return err
	}
	k8sStep("sb k8s seal, version %s", version)
	if err := sealSite(projDir, s.RepoDir, s.Age, version, s.Namespace); err != nil {
		return err
	}
	if err := writeSiteValues(s.RepoDir, s, siteURL); err != nil {
		return err
	}
	if err := git("add", "-A"); err != nil {
		return err
	}
	committer := []string{"-c", "user.name=StatBus installer", "-c", "user.email=install@statbus"}
	if out, _ := gitOut(s.RepoDir, "status", "--porcelain"); out != "" {
		if err := git(append(committer, "commit", "-q", "-m", "StatBus "+version)...); err != nil {
			return err
		}
	}
	if hasRemote {
		if err := git(append(committer, "rebase", "-q", "origin/main")...); err != nil {
			return err
		}
	}
	if err := git("push", "-q", "-u", "origin", "main"); err != nil {
		return err
	}

	k8sStep("Secrets and ConfigMaps in namespace %s (sb k8s apply)", s.Namespace)
	// Decrypted here, applied from memory; Apply creates the namespace
	// when it is missing and the credentials may.
	objs, err := k8s.Unseal(s.RepoDir)
	if err != nil {
		return err
	}
	if err := k8s.Apply(s.Namespace, objs); err != nil {
		return err
	}
	fmt.Printf("Applied %d objects to namespace %s\n", len(objs), s.Namespace)
	if err := kubectlCreate("-n", s.Namespace, "secret", "generic", "statbus-site-deploy-key",
		"--from-file=identity="+s.DeployKey, "--from-file=known_hosts="+s.KnownHosts); err != nil {
		return err
	}
	if s.Registry != "" {
		if err := kubectlCreate("-n", s.Namespace, "secret", "docker-registry", "statbus-registry",
			"--docker-server="+strings.SplitN(s.Registry, "/", 2)[0], "--docker-username="+s.RegistryUser,
			"--docker-password="+s.RegistryPassword); err != nil {
			return err
		}
		if s.RegistryCA != "" {
			if err := kubectlCreate("-n", s.Namespace, "configmap", "statbus-registry-ca", "--from-file=ca.crt="+s.RegistryCA); err != nil {
				return err
			}
		}
	}

	if err := k8sInstallGitOps(s); err != nil {
		return err
	}

	k8sStep("The upgrader's grant on the GitOps object (sb k8s grants)")
	if err := grantUpgrader(s.GitOps, s.Namespace, filepath.Join(filepath.Dir(s.RepoDir), "statbus-upgrader-grant.yaml")); err != nil {
		return err
	}

	k8sStep("Waiting for the statbus-upgrader pod to install %s", version)
	if err := waitPodInstalled(s.Namespace, version, 30*time.Minute); err != nil {
		return err
	}

	domain, err := envValue(projDir, "SITE_DOMAIN")
	if err != nil {
		return err
	}
	k8sStep("Reaching the site through its name %s (HTTPS on 443, PostgreSQL over TLS on 5432)", domain)
	return clusterReach(s.Namespace).waitSiteReachable(domain, 3*time.Minute, 5*time.Second)
}

// makeK8sSettings makes the site's settings as on a server, by the same
// steps of the server's step table (runInstall): the same questions,
// answer file (STATBUS_ENV_CONFIG), users file, trusted signer and
// certificate, then the generated files the cluster gets. The unattended
// input is checked and read first, as runInstall does before its steps.
func makeK8sSettings(projDir string) error {
	if err := validateFreshInstallInput(projDir, false); err != nil {
		return err
	}
	for _, st := range k8sSettingsSteps {
		if st.done(projDir) {
			fmt.Printf("%-16s already done\n", st.name)
			continue
		}
		k8sStep("%s", st.name)
		if err := st.run(projDir); err != nil {
			return fmt.Errorf("%s: %w", st.name, err)
		}
	}
	return nil
}

// k8sSettingsSteps are the server step table's settings steps, in its
// order (runInstall): what a Kubernetes site needs from them is its
// .env.config, .env.credentials, users file, trusted signer, certificate
// and the generated files sb k8s seal renders.
var k8sSettingsSteps = []struct {
	name string
	done func(string) bool
	run  func(string) error
}{
	{"Configuration", checkConfigDone, runCreateConfig},
	{"Credentials", checkCredsDone, runCreateCreds},
	{"Trusted signers", checkSignersDone, runTrustSignersStep},
	{"Certificate", checkInstallCertDone, runInstallCertStep},
	{"Settings", checkEnvDone, runGenerateEnv},
}

// commitShortOf is the commitShort of a values-site.yaml, "" when it
// names none.
func commitShortOf(values string) string {
	for _, l := range strings.Split(values, "\n") {
		if v, ok := strings.CutPrefix(l, "commitShort:"); ok {
			return strings.Trim(strings.TrimSpace(v), `"'`)
		}
	}
	return ""
}

// gitSSHCommand pushes with the deploy key, checking the Git host's key.
func gitSSHCommand(s k8sSite) string {
	return fmt.Sprintf("ssh -i %s -o IdentitiesOnly=yes -o UserKnownHostsFile=%s -o StrictHostKeyChecking=yes -o ControlMaster=no -o ControlPath=none", s.DeployKey, s.KnownHosts)
}

// envValue is key's value in the checkout's generated .env.
func envValue(projDir, key string) (string, error) {
	data, err := os.ReadFile(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(l, key+"="); ok && v != "" {
			return strings.Trim(v, `"'`), nil
		}
	}
	return "", fmt.Errorf("%s names no %s", filepath.Join(projDir, ".env"), key)
}

// k8sInstallGitOps points the GitOps tool at the site repository: its
// objects in its own namespace, which the cluster administrator may own.
// With rights there (kubectl auth can-i) they are applied; otherwise they
// are written for the administrator and the install stops until they are.
func k8sInstallGitOps(s k8sSite) error {
	ns, _ := k8s.GitOpsNamespace(s.GitOps)
	k8sStep("The GitOps tool (%s, namespace %s) and the site repository", s.GitOps, ns)
	knownHosts, err := os.ReadFile(s.KnownHosts)
	if err != nil {
		return err
	}
	objects := gitopsObjects(s)
	resource := "applications.argoproj.io"
	if s.GitOps == "flux" {
		resource = "helmreleases.helm.toolkit.fluxcd.io"
	}
	if ans, _ := kubectlOut("auth", "can-i", "create", resource, "-n", ns); ans != "yes" {
		// Applied by the administrator: the object shows, or (where this
		// account may not read the tool's namespace) what it deploys does.
		_, objErr := kubectlOut("-n", ns, "get", strings.Split(resource, ".")[0], "statbus")
		_, podErr := kubectlOut("-n", s.Namespace, "get", "deployment", "statbus-upgrader")
		if objErr == nil || podErr == nil {
			fmt.Printf("The site's %s objects are in place.\n", s.GitOps)
			return nil
		}
		file := filepath.Join(filepath.Dir(s.RepoDir), "statbus-gitops.yaml")
		if err := os.WriteFile(file, []byte(gitopsAdminHeader(s)+objects), 0644); err != nil {
			return err
		}
		return fmt.Errorf("you may not create %s in namespace %s: give %s to the cluster administrator (it says what to apply), then run this install again", resource, ns, file)
	}
	if s.GitOps == "argocd" {
		key, err := os.ReadFile(s.DeployKey)
		if err != nil {
			return err
		}
		secret, err := argoRepositorySecret(s.RepoURL, key)
		if err != nil {
			return err
		}
		if err := kubectl(secret, "apply", "-f", "-"); err != nil {
			return err
		}
		if err := argoKnownHosts(string(knownHosts)); err != nil {
			return err
		}
		return kubectl([]byte(objects), "apply", "-f", "-")
	}
	if err := kubectlCreate("-n", "flux-system", "secret", "generic", "statbus-site-git",
		"--from-file=identity="+s.DeployKey, "--from-file=known_hosts="+s.KnownHosts); err != nil {
		return err
	}
	repoObj, release, _ := strings.Cut(objects, "---\n")
	if err := kubectl([]byte(repoObj), "apply", "-f", "-"); err != nil {
		return err
	}
	// The HelmRelease installs what the GitRepository last fetched, which
	// for a GitRepository left from an earlier site is that site's commit
	// (flux box 2026-12-18 01:16: it began its first start on the new
	// volumes). The pushed commit is fetched first.
	pushed, err := gitOut(s.RepoDir, "rev-parse", "HEAD")
	if err != nil {
		return err
	}
	if _, err := kubectlOut("-n", "flux-system", "annotate", "gitrepository", "statbus-site", "--overwrite",
		fmt.Sprintf("reconcile.fluxcd.io/requestedAt=%d", time.Now().Unix())); err != nil {
		return fmt.Errorf("ask Flux to fetch the site repository: %w", err)
	}
	var rev string
	for range 60 {
		rev, _ = kubectlOut("-n", "flux-system", "get", "gitrepository", "statbus-site", "-o", "jsonpath={.status.artifact.revision}")
		if strings.HasSuffix(rev, pushed) {
			break
		}
		time.Sleep(2 * time.Second)
	}
	if !strings.HasSuffix(rev, pushed) {
		return fmt.Errorf("flux GitRepository statbus-site holds %q, not the pushed %s", rev, pushed)
	}
	return kubectl([]byte(release), "apply", "-f", "-")
}

// argoRepositorySecret is Argo CD's credentials for the site repository:
// a Secret in namespace argocd labelled as a repository, holding its URL
// and the deploy key. The values are in data (JSON encodes []byte as
// base64), the form the cluster stores, so applying it again is
// "unchanged".
func argoRepositorySecret(url string, deployKey []byte) ([]byte, error) {
	return json.Marshal(map[string]any{
		"apiVersion": "v1",
		"kind":       "Secret",
		"metadata": map[string]any{
			"name":      "repo-statbus-site",
			"namespace": "argocd",
			"labels":    map[string]string{"argocd.argoproj.io/secret-type": "repository"},
		},
		"data": map[string][]byte{"type": []byte("git"), "url": []byte(url), "sshPrivateKey": deployKey},
	})
}

// gitopsAdminHeader opens the file a site administrator without rights in
// the GitOps tool's namespace hands to the cluster administrator: what to
// apply, and the repository's credentials to create beside it.
func gitopsAdminHeader(s k8sSite) string {
	if s.GitOps == "argocd" {
		return fmt.Sprintf(`# For the cluster administrator (namespace argocd), from sb install --k8s:
# point Argo CD at the StatBus site repository. Apply this file, and create
# the repository's credentials beside it (the deploy key; read access is
# enough for Argo CD):
#   kubectl -n argocd create secret generic repo-statbus-site \
#     --from-literal=type=git --from-literal=url=%s \
#     --from-file=sshPrivateKey=<deploy key file>
#   kubectl -n argocd label secret repo-statbus-site argocd.argoproj.io/secret-type=repository
# and add the Git host's key lines (the site's known_hosts file) to
# ConfigMap argocd-ssh-known-hosts-cm.
`, s.RepoURL)
	}
	return `# For the cluster administrator (namespace flux-system), from sb install --k8s:
# point Flux at the StatBus site repository. Create the repository's
# credentials first (the deploy key and the Git host's known_hosts file):
#   kubectl -n flux-system create secret generic statbus-site-git \
#     --from-file=identity=<deploy key file> --from-file=known_hosts=<known_hosts file>
# then apply this file.
`
}

// argoKnownHosts adds the Git host's key lines to Argo CD's known hosts,
// keeping the lines already there.
func argoKnownHosts(knownHosts string) error {
	have, err := kubectlOut("-n", "argocd", "get", "configmap", "argocd-ssh-known-hosts-cm", "-o", "jsonpath={.data.ssh_known_hosts}")
	if err != nil {
		return fmt.Errorf("read Argo CD's known hosts: %w", err)
	}
	lines := strings.Split(have, "\n")
	for _, l := range strings.Split(strings.TrimSpace(knownHosts), "\n") {
		if l != "" && !strings.Contains(have, l) {
			lines = append(lines, l)
		}
	}
	patch := fmt.Sprintf(`{"data":{"ssh_known_hosts":%q}}`, strings.Join(lines, "\n"))
	return kubectl(nil, "-n", "argocd", "patch", "configmap", "argocd-ssh-known-hosts-cm", "--type", "merge", "-p", patch)
}

// podProbe prints what podInstalled judges, one item per line: the
// checkout's commit, whether the upgrader's unit is enabled (the marker
// ./sb install leaves and the pod's first start reads,
// statbus-upgrader firststart.go installed) and whether an install or
// upgrade holds the checkout (tmp/upgrade-in-progress.json).
const podProbe = `cd ~/statbus 2>/dev/null && git rev-parse --short=8 HEAD || echo none
[ -e ~/.config/statbus-upgrader/enabled/statbus-upgrader@$(id -un).service ] && echo enabled || echo not-enabled
[ -e ~/statbus/tmp/upgrade-in-progress.json ] && echo held || echo free`

// podInstalled judges podProbe's output: installed is version checked
// out, the upgrader enabled and no install or upgrade holding the
// checkout. Otherwise it says what is still missing.
func podInstalled(probe, version string) (bool, string) {
	lines := strings.Split(strings.TrimSpace(probe), "\n")
	if len(lines) != 3 {
		return false, "the statbus-upgrader pod is not ready yet"
	}
	switch {
	case lines[0] == "none":
		return false, "the pod has not checked out StatBus yet"
	case !strings.HasPrefix(version, lines[0]) && !strings.HasPrefix(lines[0], version):
		return false, "the pod's checkout is at " + lines[0]
	case lines[2] == "held":
		return false, "an install or upgrade is running in the pod"
	case lines[1] != "enabled":
		return false, "the pod's install has not finished"
	}
	return true, ""
}

// waitPodInstalled waits until the statbus-upgrader pod reports version
// installed (podInstalled).
func waitPodInstalled(ns, version string, within time.Duration) error {
	deadline := time.Now().Add(within)
	last := ""
	for time.Now().Before(deadline) {
		probe, err := kubectlOut("-n", ns, "exec", "deploy/statbus-upgrader", "--", "sh", "-c", podProbe)
		done, why := podInstalled(probe, version)
		if err != nil && !done {
			why = "the statbus-upgrader pod is not ready yet"
		}
		if done {
			fmt.Printf("Installed: the statbus-upgrader pod runs %s.\n", version)
			return nil
		}
		if why != last {
			fmt.Println("  " + why)
			last = why
		}
		time.Sleep(10 * time.Second)
	}
	return fmt.Errorf("the statbus-upgrader pod did not report %s installed within %s (%s); see kubectl -n %s logs deploy/statbus-upgrader", version, within, last, ns)
}
