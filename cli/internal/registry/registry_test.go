package registry

import (
	"crypto/sha256"
	"encoding/base64"
	"fmt"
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

// The digest a pod pulls by is the sha256 of the manifest's bytes as the
// registry serves them (the multi-arch index for a published image).
func TestImageDigestIsTheManifestsSHA256(t *testing.T) {
	index := `{"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[]}`
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/ghcr/x/statbus-upgrader/manifests/bbbb2222") {
			_, _ = w.Write([]byte(index))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer ts.Close()
	registryTransport = ts.Client().Transport
	defer func() { registryTransport = nil }()
	t.Setenv("DOCKER_CONFIG", t.TempDir())
	ref := strings.TrimPrefix(ts.URL, "https://") + "/ghcr/x/statbus-upgrader"
	got, err := ImageDigest(ref + ":bbbb2222")
	if want := fmt.Sprintf("sha256:%x", sha256.Sum256([]byte(index))); err != nil || got != want {
		t.Fatalf("digest %q %v, want %q", got, err, want)
	}
	if _, err := ImageDigest(ref + ":cccc3333"); err == nil {
		t.Error("a missing image has a digest")
	}
}

// An index resolves to the architecture's manifest and its config digest;
// a manifest asked by digest answers the same.
func TestImageConfigDigestFollowsTheIndexToTheArchitecture(t *testing.T) {
	cfgAmd := "sha256:" + strings.Repeat("a", 64)
	cfgArm := "sha256:" + strings.Repeat("b", 64)
	ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/manifests/bbbb2222"):
			_, _ = w.Write([]byte(`{"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[
				{"digest":"sha256:amd","platform":{"os":"linux","architecture":"amd64"}},
				{"digest":"sha256:att","platform":{"os":"unknown","architecture":"unknown"}},
				{"digest":"sha256:arm","platform":{"os":"linux","architecture":"arm64"}}]}`))
		case strings.HasSuffix(r.URL.Path, "/ghcr/x/proxy/manifests/sha256:amd"):
			_, _ = w.Write([]byte(`{"config":{"digest":"` + cfgAmd + `"}}`))
		case strings.HasSuffix(r.URL.Path, "/ghcr/x/proxy/manifests/sha256:arm"):
			_, _ = w.Write([]byte(`{"config":{"digest":"` + cfgArm + `"}}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer ts.Close()
	registryTransport = ts.Client().Transport
	defer func() { registryTransport = nil }()
	t.Setenv("DOCKER_CONFIG", t.TempDir())
	ref := strings.TrimPrefix(ts.URL, "https://") + "/ghcr/x/proxy"
	for _, c := range []struct{ ref, arch, want string }{
		{ref + ":bbbb2222", "amd64", cfgAmd},
		{ref + ":bbbb2222", "arm64", cfgArm},
		{ref + "@sha256:amd", "amd64", cfgAmd},
	} {
		if got, err := ImageConfigDigest(c.ref, c.arch); err != nil || got != c.want {
			t.Errorf("%s %s: %q %v, want %q", c.ref, c.arch, got, err, c.want)
		}
	}
	if _, err := ImageConfigDigest(ref+":cccc3333", "amd64"); err == nil {
		t.Error("a missing image resolved")
	}
}
