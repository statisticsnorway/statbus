package cmd

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/spf13/cobra"
	"github.com/statisticsnorway/statbus/cli/internal/k8s"
)

var clusterSetup struct {
	gitops, repoURL, deployKey, knownHosts string
	syncTimeout                            int
	postgres, storageClass, apiServer      string
	out, write, checkImage                 string
	check, yes                             bool
}

var k8sClusterSetupCmd = &cobra.Command{
	Use:   "cluster-setup",
	Short: "For the cluster team: plan, apply and check what a StatBus site needs from the cluster",
	Long: `Run once per site by the cluster team, with their own cluster rights,
before the StatBus administrator's sb install --k8s
(doc/kubernetes-cluster-admin.md). It shows the plan, asks, applies on yes,
checks the cluster, and writes the send-back directory (--out): the filled
checklist and the StatBus administrator's kubeconfig, which holds only the
built-in admin role in the site's namespace.

  (default)   plan, confirm, apply, check, write the send-back directory
  --write DIR the same objects as YAML only, one file each, for kubectl,
              a UI's Import YAML or your own GitOps repository
  --check     the checks alone: the objects, Argo CD's sync timeout, the
              StorageClass (two pods on one node share a ReadWriteOnce
              volume, sizes enforced), AppArmor (one process may signal
              another in a container); exits non-zero naming each fault

Decisions it asks for when no flag gives them: the GitOps tool (when both
or neither is installed), Argo CD's sync timeout, the Traefik postgres
entrypoint on 5432, and the StorageClass. Inputs from the StatBus
administrator: the site repository's URL, its read-only deploy key and the
Git host's known_hosts line.`,
	Args: cobra.NoArgs,
	RunE: func(cmd *cobra.Command, args []string) error { return runClusterSetup() },
}

func init() {
	f := k8sClusterSetupCmd.Flags()
	f.StringVar(&clusterSetup.gitops, "gitops", "", "argocd or flux (default: the one installed)")
	f.StringVar(&clusterSetup.repoURL, "repo-url", "", "the site repository's ssh URL, as the cluster reaches it")
	f.StringVar(&clusterSetup.deployKey, "deploy-key", "", "file: read-only deploy key on the site repository (private key)")
	f.StringVar(&clusterSetup.knownHosts, "known-hosts", "", "file: the Git host's known_hosts lines")
	f.IntVar(&clusterSetup.syncTimeout, "sync-timeout", 0, "Argo CD: seconds a sync may run, more than the longest migration (asked; 3600 suggested)")
	f.StringVar(&clusterSetup.postgres, "postgres-entrypoint", "", "yes or no: add Traefik's postgres entrypoint on 5432 (k3s's bundled Traefik)")
	f.StringVar(&clusterSetup.storageClass, "storage-class", "", "StorageClass the site's volumes use (default: the cluster's default class)")
	f.StringVar(&clusterSetup.apiServer, "api-server", "", "the Kube API address the StatBus administrator reaches (default: the current context's)")
	f.StringVar(&clusterSetup.out, "out", "statbus-send-back", "send-back directory: checklist.md and statbus-admin.kubeconfig")
	f.StringVar(&clusterSetup.write, "write", "", "write the objects as YAML to this directory and stop")
	f.StringVar(&clusterSetup.checkImage, "check-image", "docker.io/library/busybox:1.37", "image of the check pods (pulled as the site's images are)")
	f.BoolVar(&clusterSetup.check, "check", false, "run the checks only")
	f.BoolVar(&clusterSetup.yes, "yes", false, "apply without asking")
	k8sCmd.AddCommand(k8sClusterSetupCmd)
}

var stdinLines = bufio.NewReader(os.Stdin)

// ask returns the answer to question, def on an empty line; without a
// terminal it names flag instead, since a decision is never guessed.
func ask(question, def, flag string) (string, error) {
	if fi, err := os.Stdin.Stat(); err != nil || fi.Mode()&os.ModeCharDevice == 0 {
		if def != "" {
			return def, nil
		}
		return "", fmt.Errorf("%s: give --%s", question, flag)
	}
	if def != "" {
		fmt.Printf("%s [%s]: ", question, def)
	} else {
		fmt.Printf("%s: ", question)
	}
	l, _ := stdinLines.ReadString('\n')
	if l = strings.TrimSpace(l); l == "" {
		return def, nil
	}
	return l, nil
}

// clusterNotFound tells a kubectl get that found no object from one that
// could not look.
func clusterNotFound(err error) bool {
	var ee *exec.ExitError
	return errors.As(err, &ee) && strings.Contains(string(ee.Stderr), "NotFound")
}

// argoSettings reads the cluster team's Argo CD settings that cluster-setup
// plans against: the sync timeout and the known hosts. A ConfigMap the
// cluster lacks is unset; any other failed read is an error, so a run that
// cannot read them never plans a change to them.
func argoSettings() (syncTimeout, knownHosts string, err error) {
	read := func(cm, path string) (string, error) {
		v, err := kubectlOut("-n", "argocd", "get", "configmap", cm, "-o", "jsonpath={"+path+"}")
		if err != nil && !clusterNotFound(err) {
			return "", fmt.Errorf("read Argo CD's %s: %w", cm, err)
		}
		return v, nil
	}
	if syncTimeout, err = read("argocd-cmd-params-cm", ".data.controller\\.sync\\.timeout\\.seconds"); err != nil {
		return "", "", err
	}
	if knownHosts, err = read("argocd-ssh-known-hosts-cm", ".data.ssh_known_hosts"); err != nil {
		return "", "", err
	}
	return syncTimeout, knownHosts, nil
}

// kubectlOptional reads an object the cluster may lack: NotFound (or an
// empty list) is absent and gives "". Any other failed read is an error
// naming what and kubectl's words, so a dropped tunnel or refused
// connection is never taken for a missing object (h1dzn7).
func kubectlOptional(what string, args ...string) (string, error) {
	v, err := kubectlOut(args...)
	if err != nil && !clusterNotFound(err) {
		return "", fmt.Errorf("%s: %w", what, err)
	}
	if err != nil {
		return "", nil
	}
	return v, nil
}

// traefikAddresses is the address the cluster gave Traefik, comma-separated,
// or "" when Traefik has none.
func traefikAddresses() (string, error) {
	ips, err := kubectlOptional("Traefik's service addresses", "get", "service", "-A", "-l", "app.kubernetes.io/name=traefik", "-o", "jsonpath={.items[*].status.loadBalancer.ingress[*].ip}")
	return strings.Join(strings.Fields(ips), ","), err
}

// postgresEntrypointHeld says whether the cluster's Traefik HelmChartConfig
// holds the postgres entrypoint; --check reports it.
func postgresEntrypointHeld() (bool, error) {
	v, err := kubectlOptional("Traefik's HelmChartConfig", "-n", "kube-system", "get", "helmchartconfig", "traefik", "-o", "jsonpath={.spec.valuesContent}")
	return strings.Contains(v, "postgres:"), err
}

// checkSyncTimeout reads Argo CD's sync timeout for the checks and gives the
// fault: its judgement, or "could not read" when the read itself failed.
func checkSyncTimeout() (value, fault string) {
	v, err := kubectlOptional("Argo CD's argocd-cmd-params-cm", "-n", "argocd", "get", "configmap", "argocd-cmd-params-cm", "-o", "jsonpath={.data.controller\\.sync\\.timeout\\.seconds}")
	if err != nil {
		return "", "could not read " + err.Error()
	}
	return v, k8s.JudgeSyncTimeout(v)
}

// apiAddresses is the Kubernetes API's addresses and ports for the send-back.
func apiAddresses() (string, error) {
	return kubectlOptional("the Kubernetes API's endpoints", "get", "endpoints", "kubernetes", "-n", "default", "-o", "jsonpath={.subsets[*].addresses[*].ip} {.subsets[*].ports[*].port}")
}

func runClusterSetup() error {
	cs := &clusterSetup
	in := k8s.ClusterInput{Namespace: k8sNamespace, GitOps: cs.gitops, RepoURL: cs.repoURL, SyncTimeout: cs.syncTimeout}
	if in.GitOps == "" {
		_, argoErr := kubectlOut("get", "namespace", "argocd")
		_, fluxErr := kubectlOut("get", "namespace", "flux-system")
		switch {
		case argoErr == nil && fluxErr != nil:
			in.GitOps = "argocd"
		case fluxErr == nil && argoErr != nil:
			in.GitOps = "flux"
		default:
			g, err := ask("GitOps tool for StatBus (argocd or flux)", "", "gitops")
			if err != nil {
				return err
			}
			in.GitOps = g
		}
	}
	if _, err := k8s.GitOpsNamespace(in.GitOps); err != nil {
		return err
	}
	// The address the cluster gave Traefik, which passes TLS through to
	// Caddy: recorded for the StatBus administrator (k8s.ClusterInfo), who
	// may not read kube-system.
	if ips, err := traefikAddresses(); err != nil {
		return err
	} else {
		in.FrontAddresses = ips
	}
	if in.GitOps == "argocd" {
		var err error
		if in.ArgoSyncTimeout, in.ArgoKnownHosts, err = argoSettings(); err != nil {
			return err
		}
	}
	pg := cs.postgres
	if !cs.check {
		var missing []string
		for _, r := range [][2]string{{cs.repoURL, "--repo-url"}, {cs.deployKey, "--deploy-key"}, {cs.knownHosts, "--known-hosts"}} {
			if r[0] == "" {
				missing = append(missing, r[1])
			}
		}
		if len(missing) > 0 {
			return fmt.Errorf("the StatBus administrator gives these: %s", strings.Join(missing, ", "))
		}
		key, err := os.ReadFile(cs.deployKey)
		if err != nil {
			return err
		}
		hosts, err := os.ReadFile(cs.knownHosts)
		if err != nil {
			return err
		}
		in.DeployKey, in.KnownHosts = key, string(hosts)
		if in.GitOps == "argocd" && k8s.JudgeSyncTimeout(in.ArgoSyncTimeout) != "" && in.SyncTimeout <= 0 {
			v, err := ask("Argo CD has no sync timeout. Seconds a sync may run (more than the longest migration)", "3600", "sync-timeout")
			if err != nil {
				return err
			}
			if in.SyncTimeout, err = strconv.Atoi(v); err != nil || in.SyncTimeout <= 0 {
				return fmt.Errorf("sync timeout %q: want seconds", v)
			}
		}
		if cs.storageClass == "" {
			def, _ := storageClassName("")
			v, err := ask("StorageClass for StatBus's volumes (the StatBus administrator sets it in db.storageClass)", def, "storage-class")
			if err != nil {
				return err
			}
			cs.storageClass = v
		}
		if pg == "" {
			v, err := ask("Expose PostgreSQL on 5432 through k3s's bundled Traefik (yes or no)", "", "postgres-entrypoint")
			if err != nil {
				return err
			}
			pg = v
		}
	}
	in.PostgresEntrypoint = pg == "yes"
	if cs.check && pg == "" {
		// --check reports the entrypoint the cluster holds.
		on, err := postgresEntrypointHeld()
		if err != nil {
			return err
		}
		in.PostgresEntrypoint = on
	}
	if pg != "" && pg != "yes" && pg != "no" {
		return fmt.Errorf("--postgres-entrypoint %q: yes or no", pg)
	}
	steps, err := k8s.ClusterPlan(in)
	if err != nil {
		return err
	}
	if cs.write != "" {
		if err := k8s.WriteClusterYAML(cs.write, steps); err != nil {
			return err
		}
		fmt.Printf("Wrote %d objects to %s (README.txt gives the order).\n", len(steps), cs.write)
		return nil
	}
	if !cs.check {
		k8sStep("Plan: %d objects for site namespace %s, GitOps tool %s", len(steps), in.Namespace, in.GitOps)
		for _, s := range steps {
			fmt.Printf("  %-55s %s\n", s.Ref(), s.Title)
		}
		if !cs.yes {
			v, err := ask("Apply these objects? (yes or no)", "", "yes")
			if err != nil {
				return err
			}
			if v != "yes" && v != "y" {
				return fmt.Errorf("nothing applied (sb k8s cluster-setup --write DIR gives the same objects as YAML)")
			}
		}
		for _, s := range steps {
			k8sStep("%s", s.Title)
			if err := kubectl(s.Manifest, "apply", "-f", "-"); err != nil {
				return err
			}
			if s.Restart != "" {
				if err := kubectl(nil, "-n", s.Namespace, "rollout", "restart", s.Restart); err != nil {
					return err
				}
				if err := kubectl(nil, "-n", s.Namespace, "rollout", "status", s.Restart, "--timeout=300s"); err != nil {
					return err
				}
			}
		}
	}
	return clusterCheckAndSendBack(in, steps, !cs.check)
}

// clusterCheckAndSendBack runs the checks and writes the send-back
// directory; with kubeconfig, it also makes the StatBus administrator's
// kubeconfig. It fails naming every fault.
func clusterCheckAndSendBack(in k8s.ClusterInput, steps []k8s.ClusterStep, kubeconfig bool) error {
	cs := &clusterSetup
	var faults []string
	k8sStep("Checks")
	sb := k8s.SendBack{GitOps: in.GitOps, Namespace: in.Namespace, PostgresEntrypoint: in.PostgresEntrypoint, Kubeconfig: "statbus-admin.kubeconfig"}
	sb.Missing = k8s.MissingObjects(steps, func(s k8s.ClusterStep) (bool, error) {
		args := []string{"get", s.Resource(), s.Name}
		if s.Namespace != "" {
			args = append(args, "-n", s.Namespace)
		}
		_, err := kubectlOut(args...)
		if err == nil {
			return true, nil
		}
		if clusterNotFound(err) {
			return false, nil
		}
		return false, err
	})
	for _, m := range sb.Missing {
		faults = append(faults, "missing: "+m)
	}
	if in.GitOps == "argocd" {
		v, f := checkSyncTimeout()
		sb.SyncTimeout = v
		if f != "" {
			faults = append(faults, f)
		}
	}
	if a, err := apiAddresses(); err != nil {
		faults = append(faults, "could not read "+err.Error())
	} else {
		sb.APIAddresses = a
	}
	class, err := storageClassName(cs.storageClass)
	if err != nil {
		faults = append(faults, err.Error())
	}
	sb.StorageClass = class
	// A run stopped mid-check (Ctrl-C) leaves its pods and claim; this run
	// starts without them.
	if err := removeCheckObjects(in.Namespace); err != nil {
		faults = append(faults, err.Error())
	}
	if sb.Storage, err = storageProbe(in.Namespace, class, cs.checkImage); err != nil {
		faults = append(faults, "storage check: "+err.Error())
	} else if sb.Storage.Fault != "" {
		faults = append(faults, sb.Storage.Fault)
	}
	sb.SignalFault, err = signalProbe(in.Namespace, cs.checkImage)
	if err != nil {
		faults = append(faults, "AppArmor check: "+err.Error())
	} else if sb.SignalFault != "" {
		// After an apply it is a note, so the send-back directory is still
		// written; the cluster's administrator updates the nodes. --check
		// names it a fault.
		if kubeconfig {
			fmt.Println("Note: " + sb.SignalFault)
		} else {
			faults = append(faults, sb.SignalFault)
		}
	}
	// The checks leave nothing in the site's namespace.
	if err := removeCheckObjects(in.Namespace); err != nil {
		faults = append(faults, err.Error())
	}
	if err := os.MkdirAll(cs.out, 0700); err != nil {
		return err
	}
	if kubeconfig {
		if err := writeSiteKubeconfig(in.Namespace, filepath.Join(cs.out, sb.Kubeconfig)); err != nil {
			return err
		}
	} else {
		sb.Kubeconfig = "the kubeconfig made by the first run"
	}
	if err := os.WriteFile(filepath.Join(cs.out, "checklist.md"), []byte(sb.Markdown()), 0600); err != nil {
		return err
	}
	fmt.Print(sb.Markdown())
	if len(faults) > 0 {
		return fmt.Errorf("%d faults:\n  %s", len(faults), strings.Join(faults, "\n  "))
	}
	fmt.Printf("\nSend back the directory %s to the StatBus administrator.\n", cs.out)
	return nil
}

// storageClassName is class, or the cluster's default StorageClass.
func storageClassName(class string) (string, error) {
	if class != "" {
		return class, nil
	}
	out, err := kubectlOut("get", "storageclass", "-o", "json")
	if err != nil {
		return "", fmt.Errorf("read the StorageClasses: %w", err)
	}
	var list struct {
		Items []struct {
			Metadata struct {
				Name        string            `json:"name"`
				Annotations map[string]string `json:"annotations"`
			} `json:"metadata"`
		} `json:"items"`
	}
	if err := json.Unmarshal([]byte(out), &list); err != nil {
		return "", err
	}
	for _, i := range list.Items {
		if i.Metadata.Annotations["storageclass.kubernetes.io/is-default-class"] == "true" {
			return i.Metadata.Name, nil
		}
	}
	return "", fmt.Errorf("the cluster has no default StorageClass: give --storage-class, and the StatBus administrator sets it in db.storageClass")
}

// probePod is a check pod in ns running script, on node when given,
// mounting claim at /v when given, read-only with readOnly.
func probePod(ns, name, image, script, node, claim string, readOnly bool) []byte {
	m := map[string]any{
		"apiVersion": "v1", "kind": "Pod",
		"metadata": map[string]any{"name": name, "namespace": ns, "labels": map[string]string{"app.kubernetes.io/name": checkLabel}},
		"spec": map[string]any{
			"restartPolicy":   "Never",
			"nodeSelector":    map[string]string{"kubernetes.io/os": "linux"},
			"securityContext": map[string]any{"appArmorProfile": map[string]string{"type": "RuntimeDefault"}},
			"containers": []map[string]any{{
				"name": "check", "image": image, "command": []string{"sh", "-c", script},
			}},
		},
	}
	spec := m["spec"].(map[string]any)
	if node != "" {
		spec["nodeName"] = node
	}
	if claim != "" {
		spec["volumes"] = []map[string]any{{"name": "v", "persistentVolumeClaim": map[string]any{"claimName": claim, "readOnly": readOnly}}}
		spec["containers"].([]map[string]any)[0]["volumeMounts"] = []map[string]any{{"name": "v", "mountPath": "/v", "readOnly": readOnly}}
	}
	b, _ := json.Marshal(m)
	return b
}

// checkLabel marks the check's pods and claim (app.kubernetes.io/name), so
// removeCheckObjects finds every one, whichever run made it.
const checkLabel = "statbus-cluster-check"

// removeCheckObjects deletes the check's pods and claim in ns and waits
// until they are gone, the claim's volume with it; it names what stays.
func removeCheckObjects(ns string) error {
	sel := "app.kubernetes.io/name=" + checkLabel
	_, err := kubectlOut("-n", ns, "delete", "pod,pvc", "-l", sel, "--ignore-not-found", "--grace-period=1", "--wait", "--timeout=2m")
	left, _ := kubectlOut("-n", ns, "get", "pod,pvc", "-l", sel, "-o", "name")
	if left != "" || err != nil {
		return fmt.Errorf("the checks could not remove their objects from %s: %s (kubectl -n %s delete pod,pvc -l %s): %v", ns, strings.Join(strings.Fields(left), " "), ns, sel, err)
	}
	return nil
}

// waitLog waits until pod's log holds want, returning the log.
func waitLog(ns, pod, want string, within time.Duration) string {
	deadline := time.Now().Add(within)
	for {
		out, _ := kubectlOut("-n", ns, "logs", pod)
		if strings.Contains(out, want) || time.Now().After(deadline) {
			return out
		}
		time.Sleep(2 * time.Second)
	}
}

// The storage check's claim and pods.
const storageClaim, storageWriter, storageReader = "statbus-check-volume", "statbus-check-writer", "statbus-check-reader"

// storageProbePod is the storage check's writer or reader. The reader
// mounts the claim read-only beside the writer's read-write mount, as the
// db mounts upgrader-home beside the upgrader
// (helm/statbus/templates/db.yaml), so the check meets what the site will.
func storageProbePod(ns, name, image, node string) []byte {
	if name == storageReader {
		return probePod(ns, name, image, k8s.StorageProbeReader, node, storageClaim, true)
	}
	return probePod(ns, name, image, k8s.StorageProbeWriter, node, storageClaim, false)
}

// storageProbe tests class: a writer pod holds a ReadWriteOnce claim, a
// reader on its node reads what it wrote, and the claim's file system
// size shows whether the class enforces it.
func storageProbe(ns, class, image string) (k8s.StorageResult, error) {
	const claim, writer, reader = storageClaim, storageWriter, storageReader
	pvc, _ := json.Marshal(map[string]any{
		"apiVersion": "v1", "kind": "PersistentVolumeClaim",
		"metadata": map[string]any{"name": claim, "namespace": ns, "labels": map[string]string{"app.kubernetes.io/name": checkLabel}},
		"spec": map[string]any{"accessModes": []string{"ReadWriteOnce"}, "storageClassName": class,
			"resources": map[string]any{"requests": map[string]string{"storage": "64Mi"}}},
	})
	if err := kubectl(pvc, "apply", "-f", "-"); err != nil {
		return k8s.StorageResult{}, err
	}
	if err := kubectl(storageProbePod(ns, writer, image, ""), "apply", "-f", "-"); err != nil {
		return k8s.StorageResult{}, err
	}
	out := waitLog(ns, writer, "writer:", 3*time.Minute)
	if !strings.Contains(out, "writer:") {
		return k8s.StorageResult{}, fmt.Errorf("the writer pod did not start on StorageClass %s within 3 minutes (kubectl -n %s describe pod %s)", class, ns, writer)
	}
	node, err := kubectlOut("-n", ns, "get", "pod", writer, "-o", "jsonpath={.spec.nodeName}")
	if err != nil {
		return k8s.StorageResult{}, err
	}
	if err := kubectl(storageProbePod(ns, reader, image, node), "apply", "-f", "-"); err != nil {
		return k8s.StorageResult{}, err
	}
	out += "\n" + waitLog(ns, reader, "reader:", 2*time.Minute)
	capacity, _ := kubectlOut("-n", ns, "get", "pvc", claim, "-o", "jsonpath={.status.capacity.storage}")
	return k8s.JudgeStorage(class, out, quantityKiB(capacity)), nil
}

// quantityKiB reads a Kubernetes storage quantity (64Mi, 1Gi, 1G) in KiB;
// 0 when it cannot.
func quantityKiB(q string) int64 {
	for _, u := range []struct {
		suffix string
		kib    float64
	}{{"Ki", 1}, {"Mi", 1024}, {"Gi", 1024 * 1024}, {"Ti", 1024 * 1024 * 1024}, {"k", 1000.0 / 1024}, {"M", 1e6 / 1024}, {"G", 1e9 / 1024}, {"T", 1e12 / 1024}} {
		if n, ok := strings.CutSuffix(q, u.suffix); ok {
			v, err := strconv.ParseFloat(n, 64)
			if err != nil {
				return 0
			}
			return int64(v * u.kib)
		}
	}
	v, _ := strconv.ParseFloat(q, 64)
	return int64(v / 1024)
}

// signalProbe runs k8s.SignalProbe in a pod with the runtime's default
// AppArmor profile, as the site's pods get.
func signalProbe(ns, image string) (string, error) {
	const pod = "statbus-check-signal"
	if err := kubectl(probePod(ns, pod, image, k8s.SignalProbe, "", "", false), "apply", "-f", "-"); err != nil {
		return "", err
	}
	out := waitLog(ns, pod, "signal-", 3*time.Minute)
	if !strings.Contains(out, "signal-") {
		return "", fmt.Errorf("the check pod did not run within 3 minutes (kubectl -n %s describe pod %s)", ns, pod)
	}
	return k8s.JudgeSignal(out), nil
}

// writeSiteKubeconfig writes the StatBus administrator's kubeconfig to
// path: a 30-day token for k8s.SiteAdminAccount (run again to renew).
func writeSiteKubeconfig(ns, path string) error {
	server := clusterSetup.apiServer
	if server == "" {
		var err error
		if server, err = kubectlOut("config", "view", "--minify", "-o", "jsonpath={.clusters[0].cluster.server}"); err != nil {
			return err
		}
	}
	ca, err := kubectlOut("config", "view", "--raw", "--minify", "-o", "jsonpath={.clusters[0].cluster.certificate-authority-data}")
	if err != nil {
		return err
	}
	token, err := kubectlOut("-n", ns, "create", "token", k8s.SiteAdminAccount, "--duration=720h")
	if err != nil {
		return fmt.Errorf("make the StatBus administrator's token: %w", err)
	}
	return os.WriteFile(path, []byte(k8s.Kubeconfig(server, ca, token, ns)), 0600)
}
