package k8s

import (
	"context"
	"crypto/tls"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Maintenance turns the maintenance page on and off through the marker
// file Caddy already watches on every deployment (/statbus-maintenance/active,
// caddy/templates). On Kubernetes that directory is ConfigMap
// statbus-maintenance; the upgrader sets or clears its key "active". The
// state survives a Caddy restart, and Caddy runs the same Caddyfile as under
// Compose (no admin API opened on the pod network). The kubelet updates a
// mounted ConfigMap within about a minute, so On and Off wait until the site
// answers accordingly.
type Maintenance struct {
	Kube      *Kube
	Namespace string
	SiteURL   string // https://<SITE_DOMAIN>, reached through the proxy Service
	ProxyAddr string // proxy:443
}

func (m Maintenance) set(on bool) error {
	data := map[string]any{"active": nil}
	if on {
		data["active"] = "upgrade in progress\n"
	}
	return m.Kube.MergePatch(fmt.Sprintf("/api/v1/namespaces/%s/configmaps/statbus-maintenance", m.Namespace), map[string]any{"data": data})
}

func (m Maintenance) wait(want503 bool) error {
	host := strings.TrimPrefix(strings.TrimPrefix(m.SiteURL, "https://"), "http://")
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		TLSClientConfig: &tls.Config{ServerName: host, InsecureSkipVerify: true},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, m.ProxyAddr)
		},
	}}
	deadline := time.Now().Add(3 * time.Minute)
	for {
		resp, err := client.Get("https://" + host + "/")
		if err == nil {
			_ = resp.Body.Close()
			if (resp.StatusCode == http.StatusServiceUnavailable) == want503 {
				return nil
			}
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("site did not switch maintenance=%v within 3m (last: %v %v)", want503, resp, err)
		}
		time.Sleep(3 * time.Second)
	}
}

// IsOn reports whether the maintenance marker is set.
func (m Maintenance) IsOn() bool {
	var cm struct {
		Data map[string]string `json:"data"`
	}
	if err := m.Kube.Get(fmt.Sprintf("/api/v1/namespaces/%s/configmaps/statbus-maintenance", m.Namespace), &cm); err != nil {
		return false
	}
	_, on := cm.Data["active"]
	return on
}

func (m Maintenance) On() error {
	if err := m.set(true); err != nil {
		return err
	}
	return m.wait(true)
}

func (m Maintenance) Off() error {
	if err := m.set(false); err != nil {
		return err
	}
	return m.wait(false)
}

// ReadFileOr returns the file's content or nil when path is empty.
func ReadFileOr(path string) ([]byte, error) {
	if path == "" {
		return nil, nil
	}
	return os.ReadFile(filepath.Clean(path))
}
