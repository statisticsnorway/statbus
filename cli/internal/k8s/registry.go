package k8s

import (
	"fmt"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"
)

// ImageExists reports whether the registry has image ref (host/repo:tag),
// asking anonymously as a cluster node would for a public image, with the
// registry's standard bearer-token challenge. A missing image is (false,
// nil); a registry that cannot answer is an error, never "exists".
//
// Why: an upgrade to a version whose images are missing replaces pods that
// then never start, and the site is down until someone reverts by hand
// (design sheet, failure test F-i). The upgrader checks every image first
// and changes nothing when one is missing.
func ImageExists(ref string) (bool, error) {
	host, repo, tag, err := splitRef(ref)
	if err != nil {
		return false, err
	}
	client := &http.Client{Timeout: 20 * time.Second}
	url := fmt.Sprintf("https://%s/v2/%s/manifests/%s", host, repo, tag)
	accept := "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json"
	head := func(token string) (*http.Response, error) {
		req, _ := http.NewRequest("HEAD", url, nil)
		req.Header.Set("Accept", accept)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		return client.Do(req)
	}
	resp, err := head("")
	if err != nil {
		return false, err
	}
	resp.Body.Close()
	if resp.StatusCode == http.StatusUnauthorized {
		token, terr := anonymousToken(client, resp.Header.Get("WWW-Authenticate"), repo)
		if terr != nil {
			return false, terr
		}
		if resp, err = head(token); err != nil {
			return false, err
		}
		resp.Body.Close()
	}
	switch resp.StatusCode {
	case http.StatusOK:
		return true, nil
	case http.StatusNotFound:
		return false, nil
	default:
		return false, fmt.Errorf("%s: registry answered HTTP %d", ref, resp.StatusCode)
	}
}

var challengeParam = regexp.MustCompile(`(\w+)="([^"]*)"`)

func anonymousToken(client *http.Client, challenge, repo string) (string, error) {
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
	resp, err := client.Get(url)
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
