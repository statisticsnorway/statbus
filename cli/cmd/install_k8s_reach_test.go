package cmd

import (
	"context"
	"crypto/tls"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The k8s install ends by reaching the site through its own name (d48tfk):
// each missing step is named, in the visitor's order, and a site that
// answers on both routes passes.
func TestK8sReachNamesTheMissingStep(t *testing.T) {
	front := net.ParseIP("203.0.113.10")
	elsewhere := net.ParseIP("198.51.100.7")
	ok := func(net.IP, string) error { return nil }
	refused := func(net.IP, string) error { return errors.New("connection refused") }
	base := func() k8sReach {
		return k8sReach{
			front: func() (siteFront, error) {
				return siteFront{addrs: []net.IP{front}, what: "the address the cluster gave Caddy (Service proxy, type LoadBalancer)"}, nil
			},
			lookup:   func(context.Context, string) ([]net.IP, error) { return []net.IP{front}, nil },
			https:    ok,
			postgres: ok,
		}
	}
	cases := []struct {
		name   string
		break_ func(*k8sReach)
		want   string
	}{
		{"no public resolution", func(r *k8sReach) {
			r.lookup = func(context.Context, string) ([]net.IP, error) { return nil, errors.New("no such host") }
		}, "site.example.org does not resolve publicly (no such host): add a DNS record sending site.example.org to 203.0.113.10"},
		{"resolves elsewhere", func(r *k8sReach) {
			r.lookup = func(context.Context, string) ([]net.IP, error) { return []net.IP{elsewhere}, nil }
		}, "site.example.org resolves publicly to 198.51.100.7, elsewhere than 203.0.113.10, the address the cluster gave Caddy"},
		{"no answer on 443", func(r *k8sReach) { r.https = refused },
			"203.0.113.10 (the address the cluster gave Caddy (Service proxy, type LoadBalancer)) does not answer HTTPS on 443 for site.example.org: connection refused"},
		{"no answer on 5432", func(r *k8sReach) { r.postgres = refused },
			"does not answer PostgreSQL over TLS on 5432 for site.example.org: connection refused"},
		{"no address from the cluster", func(r *k8sReach) {
			r.front = func() (siteFront, error) { return siteFront{}, errors.New("the cluster gave Caddy no address") }
		}, "the cluster gave Caddy no address"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := base()
			c.break_(&r)
			err := r.reachSite("site.example.org")
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("got %v, want the step %q", err, c.want)
			}
		})
	}
	if err := base().reachSite("site.example.org"); err != nil {
		t.Fatalf("a site answering on both routes: %v", err)
	}
}

// The probes speak to a real TLS server: HTTPS verified for the name against
// STATBUS_K8S_SITE_CA, and PostgreSQL's direct TLS with ALPN postgresql answered
// by a startup reply.
func TestK8sReachProbesSpeakTLSAsAVisitor(t *testing.T) {
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	srv.EnableHTTP2 = false
	srv.StartTLS()
	defer srv.Close()
	ca := filepath.Join(t.TempDir(), "ca.crt")
	if err := os.WriteFile(ca, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: srv.Certificate().Raw}), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("STATBUS_K8S_SITE_CA", ca)
	// httptest's certificate covers example.com.
	if err := probeHTTPSAt(srv.Listener.Addr().String(), "example.com"); err != nil {
		t.Fatalf("HTTPS: %v", err)
	}
	if err := probeHTTPSAt(srv.Listener.Addr().String(), "wrong.example.org"); err == nil {
		t.Fatal("HTTPS for a name the certificate does not cover passed")
	}

	pg, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: srv.TLS.Certificates, NextProtos: []string{"postgresql"}})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = pg.Close() }()
	go func() {
		for {
			conn, err := pg.Accept()
			if err != nil {
				return
			}
			go func() {
				defer func() { _ = conn.Close() }()
				if tc := conn.(*tls.Conn); tc.Handshake() != nil || tc.ConnectionState().NegotiatedProtocol != "postgresql" {
					return
				}
				head := make([]byte, 8)
				if _, err := io.ReadFull(conn, head); err != nil {
					return
				}
				_, _ = conn.Write([]byte{'R', 0, 0, 0, 8, 0, 0, 0, 10})
			}()
		}
	}()
	if err := probePostgresAt(pg.Addr().String(), "example.com"); err != nil {
		t.Fatalf("PostgreSQL over TLS: %v", err)
	}
	if err := probePostgresAt(srv.Listener.Addr().String(), "example.com"); err == nil {
		t.Fatal("an HTTPS server passed as PostgreSQL")
	}
}
