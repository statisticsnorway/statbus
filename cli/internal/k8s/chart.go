package k8s

import (
	"archive/tar"
	"compress/gzip"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// FetchChart writes the Helm chart of StatBus version into dir/chart. It
// reads helm/statbus from <source>/<version>, a tar.gz of the StatBus
// repository at that commit (GitHub's codeload by default), the way a
// server fetches the files of the version it upgrades to. The upgrader pod
// runs the version before the upgrade, so its own image does not carry the
// target's chart.
func FetchChart(source, version, dir string) error {
	resp, err := (&http.Client{Timeout: 5 * time.Minute}).Get(strings.TrimRight(source, "/") + "/" + version)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("%s/%s: HTTP %d", source, version, resp.StatusCode)
	}
	return extractChart(resp.Body, filepath.Join(dir, "chart"))
}

// extractChart copies the files under <top>/helm/statbus/ of a repository
// tarball into dst, replacing what dst held.
func extractChart(r io.Reader, dst string) error {
	gz, err := gzip.NewReader(r)
	if err != nil {
		return err
	}
	tr := tar.NewReader(gz)
	if err := os.RemoveAll(dst); err != nil {
		return err
	}
	found := false
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		// GitHub tarballs have one top directory, <repo>-<sha>/.
		_, rest, ok := strings.Cut(h.Name, "/")
		if !ok {
			continue
		}
		rel, ok := strings.CutPrefix(rest, "helm/statbus/")
		if !ok || rel == "" || h.Typeflag != tar.TypeReg {
			continue
		}
		if strings.Contains(rel, "..") {
			return fmt.Errorf("unsafe path %q in the tarball", h.Name)
		}
		p := filepath.Join(dst, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0755); err != nil {
			return err
		}
		f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
		if err != nil {
			return err
		}
		if _, err := io.Copy(f, tr); err != nil {
			f.Close()
			return err
		}
		if err := f.Close(); err != nil {
			return err
		}
		found = true
	}
	if !found {
		return fmt.Errorf("no helm/statbus in the tarball")
	}
	if _, err := os.Stat(filepath.Join(dst, "Chart.yaml")); err != nil {
		return fmt.Errorf("the tarball's helm/statbus has no Chart.yaml")
	}
	return nil
}
