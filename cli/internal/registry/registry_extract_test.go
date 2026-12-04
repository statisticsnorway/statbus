package registry

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func layer(t *testing.T, files map[string]string) ([]byte, string) {
	t.Helper()
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(zw)
	for name, body := range files {
		if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o755, Size: int64(len(body)), Typeflag: tar.TypeReg}); err != nil {
			t.Fatal(err)
		}
		_, _ = tw.Write([]byte(body))
	}
	_ = tw.Close()
	_ = zw.Close()
	sum := sha256.Sum256(buf.Bytes())
	return buf.Bytes(), "sha256:" + hex.EncodeToString(sum[:])
}

// A registry serving a multi-platform statbus-sb image with two layers:
// the file comes from the topmost layer that has it, for the asked arch.
func TestExtractImageFile(t *testing.T) {
	lower, lowerDigest := layer(t, map[string]string{"sb": "old", "etc/passwd": "x"})
	upper, upperDigest := layer(t, map[string]string{"./sb": "new sb"})
	blobs := map[string][]byte{lowerDigest: lower, upperDigest: upper}
	mani, _ := json.Marshal(map[string]any{
		"mediaType": "application/vnd.oci.image.manifest.v1+json",
		"layers": []map[string]string{
			{"mediaType": "application/vnd.oci.image.layer.v1.tar+gzip", "digest": lowerDigest},
			{"mediaType": "application/vnd.oci.image.layer.v1.tar+gzip", "digest": upperDigest},
		},
	})
	maniSum := sha256.Sum256(mani)
	maniDigest := "sha256:" + hex.EncodeToString(maniSum[:])
	index, _ := json.Marshal(map[string]any{
		"mediaType": "application/vnd.oci.image.index.v1+json",
		"manifests": []map[string]any{
			{"digest": maniDigest, "platform": map[string]string{"os": "linux", "architecture": runtime.GOARCH}},
		},
	})
	corrupt := false
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/manifests/abcd1234"):
			_, _ = w.Write(index)
		case strings.HasSuffix(r.URL.Path, "/manifests/"+maniDigest):
			_, _ = w.Write(mani)
		case strings.Contains(r.URL.Path, "/blobs/"):
			b, ok := blobs[r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]]
			if !ok {
				http.NotFound(w, r)
				return
			}
			if corrupt {
				b = append([]byte{}, b...)
				b[len(b)/2] ^= 0xff
			}
			_, _ = w.Write(b)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	registryTransport = srv.Client().Transport
	defer func() { registryTransport = nil }()

	host := strings.TrimPrefix(srv.URL, "https://")
	ref := host + "/statisticsnorway/statbus-sb:abcd1234"
	dest := filepath.Join(t.TempDir(), "sb")
	if err := ExtractImageFile(ref, runtime.GOARCH, "sb", dest); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(dest)
	st, _ := os.Stat(dest)
	if string(got) != "new sb" || st.Mode().Perm() != 0o755 {
		t.Fatalf("extracted %q mode %v, want the top layer's file, 0755", got, st.Mode().Perm())
	}

	if err := ExtractImageFile(ref, runtime.GOARCH, "missing", dest); err == nil || !strings.Contains(err.Error(), "has no /missing") {
		t.Fatalf("missing file: %v", err)
	}
	if err := ExtractImageFile(ref, "s390x", "sb", dest); err == nil || !strings.Contains(err.Error(), "no linux/s390x") {
		t.Fatalf("missing arch: %v", err)
	}
	corrupt = true
	if err := ExtractImageFile(ref, runtime.GOARCH, "sb", dest); err == nil || !strings.Contains(err.Error(), "arrived with digest") {
		t.Fatalf("corrupt layer: %v", err)
	}
	if got, _ := os.ReadFile(dest); string(got) != "new sb" {
		t.Fatalf("a failed extraction replaced the file: %q", got)
	}
}

// The real statbus-sb image of a master commit yields a runnable sb for
// this machine's architecture. Network test; STATBUS_OFFLINE=1 skips it.
func TestExtractImageFileFromGHCR(t *testing.T) {
	if os.Getenv("STATBUS_OFFLINE") == "1" {
		t.Skip("offline")
	}
	dest := filepath.Join(t.TempDir(), "sb")
	ref := "ghcr.io/statisticsnorway/statbus-sb:e6f8ad5d"
	if err := ExtractImageFile(ref, runtime.GOARCH, "sb", dest); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(dest)
	if err != nil || st.Size() < 1<<20 {
		t.Fatalf("extracted sb: %v size %d", err, st.Size())
	}
	head := make([]byte, 4)
	f, _ := os.Open(dest)
	_, _ = f.Read(head)
	_ = f.Close()
	if string(head) != "\x7fELF" {
		t.Fatalf("extracted sb is not an ELF binary: %q", head)
	}
}
