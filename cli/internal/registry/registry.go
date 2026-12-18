package registry

import (
	"archive/tar"
	"compress/gzip"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// ImageExists reports whether the registry has image ref (host/repo:tag),
// with the credentials a cluster node pulls it with: the site's image pull
// secret, mounted in the upgrader pod as the standard Docker config
// (registryAuth), or anonymously when it has none for the host. The
// registry's challenge picks the scheme: Basic (Zot) sends them directly,
// Bearer (ghcr.io) exchanges them for a token. A missing image is (false,
// nil); a registry that cannot answer is an error, never "exists".
//
// Why: an upgrade to a version whose images are missing replaces pods that
// then never start, and the site is down until someone reverts by hand
// (design sheet, failure test F-i). The upgrader checks every image first
// and changes nothing when one is missing.
func ImageExists(ref string) (bool, error) {
	status, _, err := manifest("HEAD", ref, manifestAccept)
	if err != nil {
		return false, err
	}
	return status == http.StatusOK, nil
}

// ImageConfigDigest is the image ID (the config digest, sha256:<hex>) that
// ref (host/repo:tag or host/repo@sha256:<hex>) names for linux/arch: the
// content identity a node keeps however many references name the image, the
// same identity Docker reports as an image's ID. A multi-platform index is
// resolved to the arch's manifest. A missing image is an error.
//
// Why the config digest and not the reference's manifest digest: a node
// stores one image under every repository digest it was pulled by, and the
// kubelet reports any one of them as a pod's imageID (an unchanged image
// carries the digest of an older commit's tag). The config digest is the
// same whichever was reported.
func ImageConfigDigest(ref, arch string) (string, error) {
	status, body, err := manifest("GET", ref, manifestAccept)
	if err != nil {
		return "", err
	}
	if status != http.StatusOK {
		return "", fmt.Errorf("%s is not in the registry (HTTP %d)", ref, status)
	}
	var m struct {
		MediaType string `json:"mediaType"`
		Config    struct {
			Digest string `json:"digest"`
		} `json:"config"`
		Manifests []struct {
			Digest   string `json:"digest"`
			Platform struct {
				OS           string `json:"os"`
				Architecture string `json:"architecture"`
			} `json:"platform"`
		} `json:"manifests"`
	}
	if err := json.Unmarshal(body, &m); err != nil {
		return "", fmt.Errorf("%s: parse manifest: %v", ref, err)
	}
	if len(m.Manifests) > 0 {
		for _, p := range m.Manifests {
			if p.Platform.OS == "linux" && p.Platform.Architecture == arch {
				return ImageConfigDigest(Repository(ref)+"@"+p.Digest, arch)
			}
		}
		return "", fmt.Errorf("%s has no linux/%s image", ref, arch)
	}
	if !digestPattern.MatchString(m.Config.Digest) {
		return "", fmt.Errorf("%s: manifest names no config digest (%q)", ref, m.Config.Digest)
	}
	return m.Config.Digest, nil
}

const manifestAccept = "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"

// ImageDigest is the digest (sha256:<hex>) of the manifest ref names, as
// the registry stores it: the identity a pod pulls with <repo>@<digest>,
// the same on every registry that copies the image (a site's mirror). A
// missing image is an error.
func ImageDigest(ref string) (string, error) {
	status, body, err := manifest("GET", ref, manifestAccept)
	if err != nil {
		return "", err
	}
	if status != http.StatusOK {
		return "", fmt.Errorf("%s is not in the registry (HTTP %d)", ref, status)
	}
	return fmt.Sprintf("sha256:%x", sha256.Sum256(body)), nil
}

// Repository is ref without its tag or digest.
func Repository(ref string) string {
	if i := strings.Index(ref, "@"); i >= 0 {
		return ref[:i]
	}
	if i := strings.LastIndex(ref, ":"); i > strings.LastIndex(ref, "/") {
		return ref[:i]
	}
	return ref
}

// manifest asks the registry for the manifest of ref with the node's
// credentials (see ImageExists): its HTTP status and, for GET, its body.
// A registry that cannot answer is an error.
func manifest(method, ref, accept string) (int, []byte, error) {
	host, repo, tag, err := splitRef(ref)
	if err != nil {
		return 0, nil, err
	}
	client := &http.Client{Timeout: 20 * time.Second, Transport: registryTransport}
	resp, err := registryRequest(client, method, host, repo, fmt.Sprintf("https://%s/v2/%s/manifests/%s", host, repo, tag), accept, ref)
	if err != nil {
		return 0, nil, err
	}
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return 0, nil, fmt.Errorf("%s: read manifest: %v", ref, err)
	}
	switch resp.StatusCode {
	case http.StatusOK, http.StatusNotFound:
		return resp.StatusCode, body, nil
	default:
		return 0, nil, fmt.Errorf("%s: registry answered HTTP %d", ref, resp.StatusCode)
	}
}

// registryRequest sends method url with the node's credentials: first
// without, then as the registry's challenge asks (Basic directly, Bearer
// through a token). ref names the image in errors.
func registryRequest(client *http.Client, method, host, repo, url, accept, ref string) (*http.Response, error) {
	do := func(authorization string) (*http.Response, error) {
		req, _ := http.NewRequest(method, url, nil)
		if accept != "" {
			req.Header.Set("Accept", accept)
		}
		if authorization != "" {
			req.Header.Set("Authorization", authorization)
		}
		return client.Do(req)
	}
	resp, err := do("")
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusUnauthorized {
		return resp, nil
	}
	_ = resp.Body.Close()
	basic := registryAuth(host)
	challenge := resp.Header.Get("WWW-Authenticate")
	var authorization string
	if strings.HasPrefix(challenge, "Basic") {
		if basic == "" {
			return nil, fmt.Errorf("%s: registry wants credentials and the Docker config has none for %s", ref, host)
		}
		authorization = "Basic " + basic
	} else {
		token, terr := registryToken(client, challenge, repo, basic)
		if terr != nil {
			return nil, terr
		}
		authorization = "Bearer " + token
	}
	return do(authorization)
}

// registryTransport is the HTTP transport registry checks use; nil is Go's
// default (system CAs plus SSL_CERT_DIR, where the chart adds registryCA).
var registryTransport http.RoundTripper

var digestPattern = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)

var challengeParam = regexp.MustCompile(`(\w+)="([^"]*)"`)

// registryAuth returns base64 user:password for host from the Docker config
// ($DOCKER_CONFIG/config.json, else $HOME/.docker/config.json), where the
// chart mounts the site's image pull secret; "" when there is none.
func registryAuth(host string) string {
	dir := os.Getenv("DOCKER_CONFIG")
	if dir == "" {
		dir = filepath.Join(os.Getenv("HOME"), ".docker")
	}
	raw, err := os.ReadFile(filepath.Join(dir, "config.json"))
	if err != nil {
		return ""
	}
	var cfg struct {
		Auths map[string]struct {
			Auth     string `json:"auth"`
			Username string `json:"username"`
			Password string `json:"password"`
		} `json:"auths"`
	}
	if json.Unmarshal(raw, &cfg) != nil {
		return ""
	}
	for _, key := range []string{host, "https://" + host} {
		if a, ok := cfg.Auths[key]; ok {
			if a.Auth != "" {
				return a.Auth
			}
			if a.Username != "" {
				return base64.StdEncoding.EncodeToString([]byte(a.Username + ":" + a.Password))
			}
		}
	}
	return ""
}

// registryToken asks the challenge's realm for a pull token, with basic
// (base64 user:password) when there are credentials, else anonymously.
func registryToken(client *http.Client, challenge, repo, basic string) (string, error) {
	if !strings.HasPrefix(challenge, "Bearer ") {
		return "", fmt.Errorf("registry challenge %q is not Bearer", challenge)
	}
	params := map[string]string{}
	for _, m := range challengeParam.FindAllStringSubmatch(challenge, -1) {
		params[m[1]] = m[2]
	}
	scope := params["scope"]
	if scope == "" {
		scope = "repository:" + repo + ":pull"
	}
	url := fmt.Sprintf("%s?service=%s&scope=%s", params["realm"], params["service"], scope)
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return "", err
	}
	if basic != "" {
		req.Header.Set("Authorization", "Basic "+basic)
	}
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer func() { _ = resp.Body.Close() }()
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("registry token: HTTP %d", resp.StatusCode)
	}
	m := regexp.MustCompile(`"(?:token|access_token)"\s*:\s*"([^"]+)"`).FindSubmatch(body)
	if m == nil {
		return "", fmt.Errorf("registry token reply has no token")
	}
	return string(m[1]), nil
}

func splitRef(ref string) (host, repo, tag string, err error) {
	// host/repo@sha256:<hex>: the digest is what the manifests URL takes.
	if at := strings.Index(ref, "@"); at >= 0 {
		h, r, _, e := splitRef(ref[:at] + ":digest")
		return h, r, ref[at+1:], e
	}
	slash := strings.Index(ref, "/")
	colon := strings.LastIndex(ref, ":")
	if slash < 0 || colon < slash {
		return "", "", "", fmt.Errorf("image %q is not host/repository:tag", ref)
	}
	host, repo, tag = ref[:slash], ref[slash+1:colon], ref[colon+1:]
	if host == "docker.io" {
		host = "registry-1.docker.io"
		if !strings.Contains(repo, "/") {
			repo = "library/" + repo
		}
	}
	if !strings.Contains(host, ".") && !strings.Contains(host, ":") {
		// postgrest/postgrest:v16.6 — a Docker Hub short name.
		return "registry-1.docker.io", ref[:colon], tag, nil
	}
	return host, repo, tag, nil
}

// ExtractImageFile writes the file name (a path inside the image, without
// the leading slash) of image ref for linux/arch to dest, mode 0755: what
// `docker create` and `docker cp` do on a server, read straight from the
// registry with the node's credentials. The upgrader pod has no container
// engine; this is how it takes ./sb from statbus-sb:<commit_short>.
//
// Layers are read from the top down, so the file of the topmost layer that
// has it wins, as in the image's filesystem. Each layer is checked against
// its digest before the file is used. A missing image or file is an error.
func ExtractImageFile(ref, arch, name, dest string) error {
	m, err := imageManifest(ref, arch)
	if err != nil {
		return err
	}
	host, repo, _, err := splitRef(ref)
	if err != nil {
		return err
	}
	client := &http.Client{Timeout: 10 * time.Minute, Transport: registryTransport}
	for i := len(m.Layers) - 1; i >= 0; i-- {
		l := m.Layers[i]
		if !strings.HasSuffix(l.MediaType, "gzip") {
			return fmt.Errorf("%s: layer %s has media type %s; only gzip layers are read", ref, l.Digest, l.MediaType)
		}
		found, err := extractFromLayer(client, host, repo, ref, l.Digest, name, dest)
		if err != nil {
			return err
		}
		if found {
			return nil
		}
	}
	return fmt.Errorf("%s has no /%s", ref, name)
}

type imageLayer struct {
	MediaType string `json:"mediaType"`
	Digest    string `json:"digest"`
}

// imageManifest is the linux/arch image manifest of ref, through its
// index when ref names a multi-platform image.
func imageManifest(ref, arch string) (struct{ Layers []imageLayer }, error) {
	var out struct{ Layers []imageLayer }
	status, body, err := manifest("GET", ref, manifestAccept)
	if err != nil {
		return out, err
	}
	if status != http.StatusOK {
		return out, fmt.Errorf("%s is not in the registry (HTTP %d)", ref, status)
	}
	var m struct {
		Layers    []imageLayer `json:"layers"`
		Manifests []struct {
			Digest   string `json:"digest"`
			Platform struct {
				OS           string `json:"os"`
				Architecture string `json:"architecture"`
			} `json:"platform"`
		} `json:"manifests"`
	}
	if err := json.Unmarshal(body, &m); err != nil {
		return out, fmt.Errorf("%s: parse manifest: %v", ref, err)
	}
	if len(m.Manifests) > 0 {
		for _, p := range m.Manifests {
			if p.Platform.OS == "linux" && p.Platform.Architecture == arch {
				return imageManifest(Repository(ref)+"@"+p.Digest, arch)
			}
		}
		return out, fmt.Errorf("%s has no linux/%s image", ref, arch)
	}
	for _, l := range m.Layers {
		if !digestPattern.MatchString(l.Digest) {
			return out, fmt.Errorf("%s: layer digest %q is not sha256", ref, l.Digest)
		}
	}
	out.Layers = m.Layers
	return out, nil
}

// extractFromLayer downloads one layer, verifies its digest, and writes
// name to dest when the layer has it.
func extractFromLayer(client *http.Client, host, repo, ref, digest, name, dest string) (bool, error) {
	resp, err := registryRequest(client, "GET", host, repo, fmt.Sprintf("https://%s/v2/%s/blobs/%s", host, repo, digest), "", ref)
	if err != nil {
		return false, err
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return false, fmt.Errorf("%s: layer %s: registry answered HTTP %d", ref, digest, resp.StatusCode)
	}
	// The whole layer goes through the hash before the file counts: a
	// truncated or altered blob fails here, not later as a broken ./sb.
	tmp, err := os.CreateTemp(filepath.Dir(dest), ".layer-*")
	if err != nil {
		return false, err
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	defer func() { _ = tmp.Close() }()
	h := sha256.New()
	if _, err := io.Copy(io.MultiWriter(tmp, h), resp.Body); err != nil {
		return false, fmt.Errorf("%s: read layer %s: %w", ref, digest, err)
	}
	if got := "sha256:" + hex.EncodeToString(h.Sum(nil)); got != digest {
		return false, fmt.Errorf("%s: layer %s arrived with digest %s", ref, digest, got)
	}
	if _, err := tmp.Seek(0, io.SeekStart); err != nil {
		return false, err
	}
	zr, err := gzip.NewReader(tmp)
	if err != nil {
		return false, fmt.Errorf("%s: layer %s: %w", ref, digest, err)
	}
	tr := tar.NewReader(zr)
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			return false, nil
		}
		if err != nil {
			return false, fmt.Errorf("%s: layer %s: %w", ref, digest, err)
		}
		if strings.TrimPrefix(hdr.Name, "./") != name || hdr.Typeflag != tar.TypeReg {
			continue
		}
		part := dest + ".part"
		f, err := os.OpenFile(part, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o755)
		if err != nil {
			return false, err
		}
		if _, err := io.Copy(f, tr); err != nil {
			_ = f.Close()
			_ = os.Remove(part)
			return false, fmt.Errorf("%s: extract /%s: %w", ref, name, err)
		}
		if err := f.Close(); err != nil {
			_ = os.Remove(part)
			return false, err
		}
		return true, os.Rename(part, dest)
	}
}
