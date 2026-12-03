package k8s

import (
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The preflight answers from the real registry: a published StatBus image
// exists, an unpublished tag does not, and Docker Hub short names resolve.
// Network test; STATBUS_OFFLINE=1 skips it.
func TestImageExistsAgainstPublicRegistries(t *testing.T) {
	if os.Getenv("STATBUS_OFFLINE") == "1" {
		t.Skip("offline")
	}
	for ref, want := range map[string]bool{
		"ghcr.io/statisticsnorway/statbus-db:37c456d0": true,
		"ghcr.io/statisticsnorway/statbus-db:deadbeef": false,
		"postgrest/postgrest:v16.6":                    true,
	} {
		got, err := ImageExists(ref)
		if err != nil {
			t.Errorf("%s: %v", ref, err)
			continue
		}
		if got != want {
			t.Errorf("%s: exists=%v, want %v", ref, got, want)
		}
	}
}

func TestSplitRef(t *testing.T) {
	for ref, want := range map[string][3]string{
		"ghcr.io/statisticsnorway/statbus-db:abc": {"ghcr.io", "statisticsnorway/statbus-db", "abc"},
		"postgrest/postgrest:v16.6":               {"registry-1.docker.io", "postgrest/postgrest", "v16.6"},
		"127.0.0.1:5000/statbus/statbus-db:abc":   {"127.0.0.1:5000", "statbus/statbus-db", "abc"},
	} {
		h, r, tag, err := splitRef(ref)
		if err != nil || [3]string{h, r, tag} != want {
			t.Errorf("%s: %s %s %s %v", ref, h, r, tag, err)
		}
	}
}

// A private registry (Zot) answers Basic; the upgrader pod has the site's
// image pull secret as its Docker config and sends those credentials.
func TestImageExistsSendsDockerConfigCredentialsOnBasic(t *testing.T) {
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if u, p, ok := r.BasicAuth(); !ok || u != "site" || p != "pw" {
			w.Header().Set("WWW-Authenticate", `Basic realm="zot"`)
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		if strings.HasSuffix(r.URL.Path, "/manifests/aaaa1111") {
			w.WriteHeader(http.StatusOK)
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer ts.Close()
	registryTransport = ts.Client().Transport
	defer func() { registryTransport = nil }()
	host := strings.TrimPrefix(ts.URL, "https://")
	dir := t.TempDir()
	t.Setenv("DOCKER_CONFIG", dir)
	ref := host + "/ghcr/statisticsnorway/statbus-db:"
	if _, err := ImageExists(ref + "aaaa1111"); err == nil {
		t.Fatal("no credentials: want an error, not an answer")
	}
	auth := base64.StdEncoding.EncodeToString([]byte("site:pw"))
	if err := os.WriteFile(filepath.Join(dir, "config.json"), []byte(`{"auths":{"`+host+`":{"auth":"`+auth+`"}}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	for tag, want := range map[string]bool{"aaaa1111": true, "bbbb2222": false} {
		got, err := ImageExists(ref + tag)
		if err != nil || got != want {
			t.Errorf("%s: exists=%v err=%v, want %v", tag, got, err, want)
		}
	}
}
