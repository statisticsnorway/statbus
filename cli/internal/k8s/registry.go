package k8s

import (
	"encoding/base64"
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
				return ImageConfigDigest(repository(ref)+"@"+p.Digest, arch)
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

// repository is ref without its tag or digest.
func repository(ref string) string {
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
	url := fmt.Sprintf("https://%s/v2/%s/manifests/%s", host, repo, tag)
	do := func(authorization string) (*http.Response, error) {
		req, _ := http.NewRequest(method, url, nil)
		req.Header.Set("Accept", accept)
		if authorization != "" {
			req.Header.Set("Authorization", authorization)
		}
		return client.Do(req)
	}
	resp, err := do("")
	if err != nil {
		return 0, nil, err
	}
	if resp.StatusCode == http.StatusUnauthorized {
		resp.Body.Close()
		basic := registryAuth(host)
		challenge := resp.Header.Get("WWW-Authenticate")
		var authorization string
		if strings.HasPrefix(challenge, "Basic") {
			if basic == "" {
				return 0, nil, fmt.Errorf("%s: registry wants credentials and the Docker config has none for %s", ref, host)
			}
			authorization = "Basic " + basic
		} else {
			token, terr := registryToken(client, challenge, repo, basic)
			if terr != nil {
				return 0, nil, terr
			}
			authorization = "Bearer " + token
		}
		if resp, err = do(authorization); err != nil {
			return 0, nil, err
		}
	}
	defer resp.Body.Close()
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
	defer resp.Body.Close()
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
