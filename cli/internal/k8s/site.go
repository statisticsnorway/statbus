package k8s

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
)

// Site repository layout (design sheet 9b, L2). The site repository is the
// record of what runs: the chart's values for this site and every object
// `Render` produces. Secrets are stored SOPS-encrypted for the site's age
// recipient, so the repository can live in any Git host the site trusts;
// ConfigMaps are stored as they are.
//
//	values-site.yaml          commitShort and the site's chart values
//	objects/<name>.json       ConfigMaps (plain)
//	objects/<name>.sops.json  Secrets (data encrypted with SOPS + age)
//	.sops.yaml                the age recipient, so `sops edit` works
const (
	ValuesFile = "values-site.yaml"
	ObjectsDir = "objects"
)

// Seal writes objs into the site repository at repo, encrypting Secrets for
// ageRecipient with the sops binary. Objects already present with the same
// plaintext keep their ciphertext, so an unchanged Secret is no Git change.
func Seal(repo, ageRecipient string, objs []Object) error {
	if err := os.MkdirAll(repo, 0755); err != nil {
		return err
	}
	sopsCfg := fmt.Sprintf("creation_rules:\n  - path_regex: \\.sops\\.json$\n    encrypted_regex: ^(data|stringData)$\n    age: %s\n", ageRecipient)
	if err := os.WriteFile(filepath.Join(repo, ".sops.yaml"), []byte(sopsCfg), 0644); err != nil {
		return err
	}
	return seal(repo, ageRecipient, objs, true)
}

// Reseal writes objs, which the caller knows changed, into the site
// repository at repo, encrypting Secrets for the recipient its .sops.yaml
// names: the public key alone, so the upgrader pod seals what it writes
// to the cluster without the private key ever entering it (L2).
func Reseal(repo string, objs []Object) error {
	recipient, err := SiteRecipient(repo)
	if err != nil {
		return err
	}
	return seal(repo, recipient, objs, false)
}

// seal writes objs into repo's objects/, Secrets encrypted for
// ageRecipient. With compare, a Secret whose sealed copy decrypts to the
// same plaintext keeps its ciphertext.
func seal(repo, ageRecipient string, objs []Object, compare bool) error {
	dir := filepath.Join(repo, ObjectsDir)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	for _, o := range objs {
		plain, err := json.MarshalIndent(o.Manifest, "", "  ")
		if err != nil {
			return err
		}
		base := strings.TrimSuffix(o.Name, ".json")
		if !o.Secret {
			if err := os.WriteFile(filepath.Join(dir, base+".json"), append(plain, '\n'), 0644); err != nil {
				return err
			}
			continue
		}
		path := filepath.Join(dir, base+".sops.json")
		if _, statErr := os.Stat(path); statErr == nil && compare {
			old, err := decryptFile(path)
			if err == nil && sameJSON(old, plain) {
				continue
			}
			if err != nil {
				// Without the age private key the old value cannot be
				// compared, so the Secret is encrypted afresh: a Git change
				// even when nothing changed. Said, so it is not a surprise.
				fmt.Fprintf(os.Stderr, "%s: cannot decrypt the sealed copy to compare (%v); re-encrypting. Set SOPS_AGE_KEY_FILE to keep unchanged Secrets unchanged.\n", o.Name, err)
			}
		}
		cmd := exec.Command("sops", "--encrypt", "--age", ageRecipient,
			"--encrypted-regex", "^(data|stringData)$",
			"--input-type", "json", "--output-type", "json", "/dev/stdin")
		cmd.Stdin = bytes.NewReader(plain)
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		out, err := cmd.Output()
		if err != nil {
			return fmt.Errorf("sops encrypt %s: %v: %s", o.Name, err, stderr.String())
		}
		if err := os.WriteFile(path, out, 0644); err != nil {
			return err
		}
	}
	return nil
}

// Unseal reads every object of the site repository, decrypting Secrets
// with the age identity sops finds (SOPS_AGE_KEY_FILE), and returns them
// as JSON manifests ready for kubectl apply.
func Unseal(repo string) ([][]byte, error) {
	entries, err := os.ReadDir(filepath.Join(repo, ObjectsDir))
	if err != nil {
		return nil, err
	}
	var out [][]byte
	for _, e := range entries {
		path := filepath.Join(repo, ObjectsDir, e.Name())
		var data []byte
		switch {
		case strings.HasSuffix(e.Name(), ".sops.json"):
			data, err = decryptFile(path)
		case strings.HasSuffix(e.Name(), ".json"):
			data, err = os.ReadFile(path)
		default:
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("%s: %w", e.Name(), err)
		}
		out = append(out, data)
	}
	return out, nil
}

func decryptFile(path string) ([]byte, error) {
	if _, err := os.Stat(path); err != nil {
		return nil, err
	}
	cmd := exec.Command("sops", "--decrypt", "--input-type", "json", "--output-type", "json", path)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("sops decrypt: %v: %s", err, strings.TrimSpace(stderr.String()))
	}
	return out, nil
}

func sameJSON(a, b []byte) bool {
	var x, y any
	if json.Unmarshal(a, &x) != nil || json.Unmarshal(b, &y) != nil {
		return false
	}
	xa, _ := json.Marshal(x)
	ya, _ := json.Marshal(y)
	return bytes.Equal(xa, ya)
}

// SetCommitShort writes the version the site runs into values-site.yaml,
// keeping every other line the site wrote: every service at that version
// (no service keeps a version of its own).
func SetCommitShort(repo, commitShort string) error {
	for _, svc := range versionedServices {
		if err := RemoveValue(repo, serviceVersionKey(svc)); err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	return SetValue(repo, "commitShort", commitShort)
}

// serviceVersionKey is the values-site.yaml key of a service's own version,
// which the chart's statbus.image prefers to commitShort.
func serviceVersionKey(svc string) string { return svc + "CommitShort" }

// versionedServices are the services the upgrader switches whose image the
// chart tags with the version (rest runs postgrestImage).
var versionedServices = []string{"db", "app", "worker", "proxy"}

// RecreateAt moves the site to version as Docker Compose recreates the
// services it is told to start (`up --no-deps <services>`): commitShort
// becomes version, the started services run it, and every other service the
// upgrader switches keeps the version it ran (its own key) until it is
// started at the site's version.
func RecreateAt(repo, version string, started []string) error {
	current, err := CommitShort(repo)
	if err != nil {
		return err
	}
	for _, svc := range versionedServices {
		if slices.Contains(started, svc) {
			if err := RemoveValue(repo, serviceVersionKey(svc)); err != nil {
				return err
			}
			continue
		}
		own, err := ServiceCommitShort(repo, svc)
		if err != nil {
			return err
		}
		if own == current && own != version {
			if err := SetValue(repo, serviceVersionKey(svc), own); err != nil {
				return err
			}
		}
		if own == version {
			if err := RemoveValue(repo, serviceVersionKey(svc)); err != nil {
				return err
			}
		}
	}
	return SetValue(repo, "commitShort", version)
}

// ServiceCommitShort is the version a service's workload runs: its own
// key, else the site's commitShort (the chart's statbus.image).
func ServiceCommitShort(repo, svc string) (string, error) {
	data, err := os.ReadFile(filepath.Join(repo, ValuesFile))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(l, serviceVersionKey(svc)+":"); ok {
			return strings.Trim(strings.TrimSpace(v), `"'`), nil
		}
	}
	return CommitShort(repo)
}

// ServiceSettings is the settings version a service's pods carry
// (annotation statbus/settings, chart statbus.settingsAnnotation): its
// <svc>Settings value, empty when the upgrader never wrote one.
func ServiceSettings(repo, svc string) (string, error) {
	return Value(repo, settingsKey(svc))
}

// Value is a top-level scalar key of values-site.yaml, empty when absent.
func Value(repo, key string) (string, error) {
	data, err := os.ReadFile(filepath.Join(repo, ValuesFile))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(l, key+":"); ok {
			return strings.Trim(strings.TrimSpace(v), `"'`), nil
		}
	}
	return "", nil
}

// SetValue sets a top-level scalar key of values-site.yaml, keeping every
// other line the site wrote.
func SetValue(repo, key, value string) error {
	path := filepath.Join(repo, ValuesFile)
	data, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		data = []byte("# The site's chart values. The upgrader changes commitShort to upgrade.\n")
	} else if err != nil {
		return err
	}
	line := fmt.Sprintf("%s: %q", key, value)
	var lines []string
	found := false
	for _, l := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
		if strings.HasPrefix(l, key+":") {
			l, found = line, true
		}
		lines = append(lines, l)
	}
	if !found {
		lines = append(lines, line)
	}
	return os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0644)
}

// RemoveValue deletes a top-level scalar key of values-site.yaml.
func RemoveValue(repo, key string) error {
	path := filepath.Join(repo, ValuesFile)
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var lines []string
	for _, l := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
		if !strings.HasPrefix(l, key+":") {
			lines = append(lines, l)
		}
	}
	return os.WriteFile(path, []byte(strings.Join(lines, "\n")+"\n"), 0644)
}

// SetRunning sets running.<service> (true or false) in values-site.yaml:
// the site's named switch per service (owner decision 2026-12-02, option
// A). The block is kept as the last top-level key, one line per service, so
// the upgrader's commits change exactly the lines they mean.
func SetRunning(repo, service string, on bool) error {
	path := filepath.Join(repo, ValuesFile)
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	state := map[string]string{}
	var order []string
	var rest []string
	in := false
	for _, l := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
		if l == "running:" {
			in = true
			continue
		}
		if in && strings.HasPrefix(l, "  ") {
			k, v, _ := strings.Cut(strings.TrimSpace(l), ":")
			state[k] = strings.TrimSpace(v)
			order = append(order, k)
			continue
		}
		in = false
		rest = append(rest, l)
	}
	if _, ok := state[service]; !ok {
		order = append(order, service)
	}
	state[service] = fmt.Sprint(on)
	rest = append(rest, "running:")
	for _, k := range order {
		rest = append(rest, fmt.Sprintf("  %s: %s", k, state[k]))
	}
	return os.WriteFile(path, []byte(strings.Join(rest, "\n")+"\n"), 0644)
}

// upgraderDigestKey is the values-site.yaml key naming the statbus-upgrader
// image the upgrader pod runs, by digest (chart statbus.upgraderImage).
const upgraderDigestKey = "upgraderDigest"

// UpgraderImage is the statbus-upgrader image of version in registry: the
// frame of the upgrader pod that version runs in (cli/Dockerfile.upgrader).
func UpgraderImage(registry, version string) string {
	return registry + "/statbus-upgrader:" + version
}

// UpgraderDigest reads the digest of the statbus-upgrader image the site's
// upgrader pod runs from values-site.yaml ("" when it names none).
func UpgraderDigest(repo string) (string, error) {
	data, err := os.ReadFile(filepath.Join(repo, ValuesFile))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(l, upgraderDigestKey+":"); ok {
			return strings.Trim(strings.TrimSpace(v), `"'`), nil
		}
	}
	return "", nil
}

// SetUpgraderDigest writes the statbus-upgrader image the site's upgrader
// pod runs, by digest, into values-site.yaml.
func SetUpgraderDigest(repo, digest string) error {
	return SetValue(repo, upgraderDigestKey, digest)
}

// ReleaseRegistry is where StatBus releases publish their images. A site's
// own registry (chart value registry) mirrors it and keeps their digests,
// so a digest resolved here names the same image there.
const ReleaseRegistry = "ghcr.io/statisticsnorway"

// CommitShort reads the version from values-site.yaml.
func CommitShort(repo string) (string, error) {
	data, err := os.ReadFile(filepath.Join(repo, ValuesFile))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(l, "commitShort:"); ok {
			return strings.Trim(strings.TrimSpace(v), `"'`), nil
		}
	}
	return "", fmt.Errorf("commitShort missing in %s", ValuesFile)
}

// VendorChart replaces <repo>/chart with the chart of the StatBus version
// being installed (projDir/helm/statbus). The GitOps tool deploys the chart
// from the site repository, so one commit changes the version and the chart
// together, and Argo CD and Flux read the same path.
func VendorChart(projDir, repo string) error {
	src := filepath.Join(projDir, "helm", "statbus")
	if _, err := os.Stat(filepath.Join(src, "Chart.yaml")); err != nil {
		return fmt.Errorf("chart not found: %w", err)
	}
	dst := filepath.Join(repo, "chart")
	if err := os.RemoveAll(dst); err != nil {
		return err
	}
	return os.CopyFS(dst, os.DirFS(src))
}

// SiteRecipient returns the age recipient recorded in the site repository's
// .sops.yaml by an earlier Seal.
func SiteRecipient(repo string) (string, error) {
	data, err := os.ReadFile(filepath.Join(repo, ".sops.yaml"))
	if err != nil {
		return "", err
	}
	for _, l := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(l), "age:"); ok {
			return strings.TrimSpace(v), nil
		}
	}
	return "", fmt.Errorf("no age recipient in %s/.sops.yaml", repo)
}

// EnvCommitShort is the version the checkout's generated .env names.
func EnvCommitShort(projDir string) (string, error) {
	f, err := dotenv.Load(filepath.Join(projDir, ".env"))
	if err != nil {
		return "", err
	}
	v, ok := f.Get("COMMIT_SHORT")
	if !ok || v == "" {
		return "", fmt.Errorf("COMMIT_SHORT missing in .env: pass --version")
	}
	return v, nil
}

// Apply applies manifests to namespace ns with kubectl (current context),
// creating the namespace when the credentials allow it and it is missing.
func Apply(ns string, manifests [][]byte) error {
	if exec.Command("kubectl", "get", "namespace", ns).Run() != nil {
		if out, err := exec.Command("kubectl", "create", "namespace", ns).CombinedOutput(); err != nil {
			return fmt.Errorf("namespace %s missing and not creatable: %v: %s", ns, err, out)
		}
	}
	var list bytes.Buffer
	list.WriteString(`{"apiVersion":"v1","kind":"List","items":[`)
	for i, m := range manifests {
		// The objects belong to the namespace they are applied to, not the
		// one they were sealed for: a site installed under a namespace its
		// administrator chose uses the same site repository.
		var obj map[string]any
		if err := json.Unmarshal(m, &obj); err != nil {
			return fmt.Errorf("manifest %d: %w", i, err)
		}
		if meta, ok := obj["metadata"].(map[string]any); ok {
			meta["namespace"] = ns
		}
		b, err := json.Marshal(obj)
		if err != nil {
			return err
		}
		if i > 0 {
			list.WriteByte(',')
		}
		list.Write(b)
	}
	list.WriteString("]}")
	cmd := exec.Command("kubectl", "apply", "-n", ns, "-f", "-")
	cmd.Stdin = &list
	cmd.Stdout = os.Stdout
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("kubectl apply: %v: %s", err, stderr.String())
	}
	return nil
}

// EgressProxyEnabled reports whether values-site.yaml switches the egress
// proxy on (egressProxy.enabled: true; the chart's default is off), so the
// upgrader's image check includes statbus-egress.
func EgressProxyEnabled(repo string) bool {
	data, err := os.ReadFile(filepath.Join(repo, ValuesFile))
	if err != nil {
		return false
	}
	in := false
	for _, l := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(l, "egressProxy:") {
			in = true
			if strings.Contains(l, "enabled: true") {
				return true
			}
			continue
		}
		if in && strings.HasPrefix(l, "  ") {
			k, v, _ := strings.Cut(strings.TrimSpace(l), ":")
			if k == "enabled" && strings.TrimSpace(v) == "true" {
				return true
			}
			continue
		}
		in = false
	}
	return false
}

// TakeSiteFiles writes the site's files sealed in the site repository's
// local copy repo at ref (its fetched main branch: the working tree may
// hold the operator's uncommitted edits, which stay) (SiteFiles:
// .env.config, .env, .env.credentials, .users.yml, the Caddy config and a
// provided certificate) into the checkout at projDir, decrypting with the
// operator's age key (SOPS_AGE_KEY_FILE). The sealed copy is the upgrader
// pod's checkout, the site's one home of its settings (skjn5m), so a
// workstation's install on an existing site works from the site's
// settings, not its own older ones. It reports false, and writes nothing,
// for a new site repository (nothing sealed yet).
func TakeSiteFiles(repo, ref, projDir string) (bool, error) {
	show := func(name string) ([]byte, error) {
		return exec.Command("git", "-C", repo, "show", ref+":"+ObjectsDir+"/"+name).Output()
	}
	if exec.Command("git", "-C", repo, "cat-file", "-e", ref+":"+ObjectsDir+"/project-files.sops.json").Run() != nil {
		return false, nil
	}
	sealedDir, err := os.MkdirTemp("", "statbus-sealed-")
	if err != nil {
		return false, err
	}
	defer os.RemoveAll(sealedDir)
	type object struct {
		Data map[string]string `json:"data"`
	}
	read := func(name string, secret bool) (map[string]string, error) {
		raw, err := show(name)
		if err != nil {
			return nil, fmt.Errorf("%s at %s: %w", name, ref, err)
		}
		if secret {
			// sops reads a file; the ciphertext is no secret.
			path := filepath.Join(sealedDir, name)
			if err := os.WriteFile(path, raw, 0o600); err != nil {
				return nil, err
			}
			if raw, err = decryptFile(path); err != nil {
				return nil, fmt.Errorf("%s: %w", name, err)
			}
		}
		var o object
		if err := json.Unmarshal(raw, &o); err != nil {
			return nil, fmt.Errorf("%s: %w", name, err)
		}
		if !secret {
			return o.Data, nil
		}
		plain := map[string]string{}
		for k, v := range o.Data {
			b, err := base64.StdEncoding.DecodeString(v)
			if err != nil {
				return nil, fmt.Errorf("%s %s: %w", name, k, err)
			}
			plain[k] = string(b)
		}
		return plain, nil
	}
	files, err := read("project-files.sops.json", true)
	if err != nil {
		return false, err
	}
	caddy, err := read("caddy-config.json", false)
	if err != nil {
		return false, err
	}
	certs, err := read("custom-certs.sops.json", true)
	if err != nil {
		return false, err
	}
	write := func(dir string, data map[string]string, mode os.FileMode) error {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
		for name, content := range data {
			if name != filepath.Base(name) {
				return fmt.Errorf("sealed file name %q is not a plain name", name)
			}
			if err := os.WriteFile(filepath.Join(dir, name), []byte(content), mode); err != nil {
				return err
			}
			if err := os.Chmod(filepath.Join(dir, name), mode); err != nil {
				return err
			}
		}
		return nil
	}
	// The project files hold credentials and the certificate its key:
	// readable by the owner only. A users file the site has none of is
	// not the site's.
	if err := write(projDir, files, 0o600); err != nil {
		return false, err
	}
	if _, ok := files[".users.yml"]; !ok {
		if err := os.Remove(filepath.Join(projDir, ".users.yml")); err != nil && !os.IsNotExist(err) {
			return false, err
		}
	}
	if err := write(filepath.Join(projDir, "caddy", "config"), caddy, 0o644); err != nil {
		return false, err
	}
	if len(certs) > 0 {
		if err := write(filepath.Join(projDir, "caddy", "data", "custom-certs"), certs, 0o600); err != nil {
			return false, err
		}
	}
	return true, nil
}
