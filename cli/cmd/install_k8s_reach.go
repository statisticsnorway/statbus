package cmd

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/k8s"
)

// The last step of install.sh --k8s (design rows L4, L6, L10): reach the
// site as a visitor does, through its own name: public DNS, then HTTPS on
// 443 and PostgreSQL over TLS on 5432 (SNI and ALPN postgresql, as pgAdmin
// and DBeaver connect) at the address public DNS gives. When the site
// cannot be reached the install names the one missing step and fails. The
// cluster's own resolver is the cluster team's, so nothing here asks it.

// siteFront is where the cluster sends visitors to Caddy: the proxy
// Service's LoadBalancer address, or, with Traefik passing TLS through, the
// ingress controller's.
type siteFront struct {
	addrs []net.IP
	what  string // how the cluster gave it, for the messages
	// unverifiable: the address is not readable with the site
	// administrator's namespace rights and cluster-setup recorded none; the
	// check then probes where public DNS sends the name.
	unverifiable bool
}

// k8sReach is what the reach check uses; tests substitute each part.
type k8sReach struct {
	front    func() (siteFront, error)
	lookup   func(ctx context.Context, name string) ([]net.IP, error)
	https    func(ip net.IP, domain string) error
	postgres func(ip net.IP, domain string) error
}

// reachSite runs the visitor's steps once, in order, and returns the first
// that is missing, or nil when the site answers through its name on both.
func (r k8sReach) reachSite(domain string) error {
	front, err := r.front()
	if err != nil {
		return err
	}
	ips, err := r.lookup(context.Background(), domain)
	if err != nil || len(ips) == 0 {
		reason := "no address"
		if err != nil {
			reason = oneLine(err.Error())
		}
		return fmt.Errorf("%s does not resolve publicly (%s): add a DNS record sending %s to %s, %s", domain, reason, domain, joinIPs(front.addrs), front.what)
	}
	var at net.IP
	if front.unverifiable {
		at = ips[0]
	}
	for _, ip := range ips {
		if containsIP(front.addrs, ip) {
			at = ip
			break
		}
	}
	if at == nil {
		return fmt.Errorf("%s resolves publicly to %s, elsewhere than %s, %s: point its DNS record there", domain, joinIPs(ips), joinIPs(front.addrs), front.what)
	}
	if err := r.https(at, domain); err != nil {
		return fmt.Errorf("%s (%s) does not answer HTTPS on 443 for %s: %s", at, front.what, domain, oneLine(err.Error()))
	}
	if err := r.postgres(at, domain); err != nil {
		return fmt.Errorf("%s (%s) does not answer PostgreSQL over TLS on 5432 for %s: %s", at, front.what, domain, oneLine(err.Error()))
	}
	fmt.Printf("The site answers through its name: https://%s and PostgreSQL over TLS on %s:5432 (%s).\n", domain, domain, at)
	return nil
}

// waitSiteReachable repeats reachSite within budget: a new LoadBalancer
// address, Caddy's first certificate load or a DNS record can still be on
// their way when the upgrader pod reports the install.
func (r k8sReach) waitSiteReachable(domain string, budget, interval time.Duration) error {
	deadline := time.Now().Add(budget)
	for {
		err := r.reachSite(domain)
		if err == nil || time.Now().After(deadline) {
			return err
		}
		time.Sleep(interval)
	}
}

func joinIPs(ips []net.IP) string {
	s := make([]string, 0, len(ips))
	for _, ip := range ips {
		s = append(s, ip.String())
	}
	if len(s) == 0 {
		return "no address"
	}
	return strings.Join(s, ", ")
}

// clusterReach is the reach check against the live cluster.
func clusterReach(namespace string) k8sReach {
	return k8sReach{
		front:    func() (siteFront, error) { return clusterFront(namespace) },
		lookup:   publicDNSLookup,
		https:    probeSiteHTTPS,
		postgres: probeSitePostgres,
	}
}

type k8sService struct {
	Metadata struct{ Name, Namespace string }
	Spec     struct{ Type string }
	Status   struct {
		LoadBalancer struct {
			Ingress []struct{ IP, Hostname string }
		}
	}
}

func (s k8sService) addrs() []net.IP {
	var ips []net.IP
	for _, in := range s.Status.LoadBalancer.Ingress {
		if ip := net.ParseIP(in.IP); ip != nil {
			ips = append(ips, ip)
		}
	}
	return ips
}

// clusterFront reads the address the cluster gave Caddy (design L10): the
// proxy Service's when it is a LoadBalancer, else Traefik's LoadBalancer
// Service, which passes TLS through to Caddy.
func clusterFront(namespace string) (siteFront, error) {
	out, err := kubectlOut("-n", namespace, "get", "service", "proxy", "-o", "json")
	if err != nil {
		return siteFront{}, fmt.Errorf("read the proxy Service in %s: %w", namespace, err)
	}
	var proxy k8sService
	if err := json.Unmarshal([]byte(out), &proxy); err != nil {
		return siteFront{}, err
	}
	if proxy.Spec.Type == "LoadBalancer" {
		what := "the address the cluster gave Caddy (Service proxy, type LoadBalancer)"
		if ips := proxy.addrs(); len(ips) > 0 {
			return siteFront{addrs: ips, what: what}, nil
		}
		return siteFront{}, fmt.Errorf("the cluster gave Caddy no address: Service proxy (type LoadBalancer) in %s has none; the cluster needs a LoadBalancer provider (the cloud's, k3s ServiceLB, MetalLB or kube-vip)", namespace)
	}
	info, _ := clusterInfo(namespace)
	if f := frontFrom(proxy, info); !f.unverifiable {
		return f, nil
	}
	// A cluster administrator's credentials read Traefik's Service directly.
	out, err = kubectlOut("get", "service", "-A", "-l", "app.kubernetes.io/name=traefik", "-o", "json")
	if err == nil {
		var list struct{ Items []k8sService }
		if json.Unmarshal([]byte(out), &list) == nil {
			for _, svc := range list.Items {
				if ips := svc.addrs(); len(ips) > 0 {
					return siteFront{addrs: ips, what: fmt.Sprintf("the address the cluster gave Traefik, which passes TLS through to Caddy (Service %s/%s)", svc.Metadata.Namespace, svc.Metadata.Name)}, nil
				}
			}
		}
	}
	return frontFrom(proxy, nil), nil
}

// frontFrom is the front Caddy is reached through, from what the site's
// administrator may read: the proxy Service, or the Traefik addresses sb k8s
// cluster-setup recorded in the site's namespace (k8s.ClusterInfo). Neither
// there, the front is unverifiable from here.
func frontFrom(proxy k8sService, info map[string]string) siteFront {
	if ips := proxy.addrs(); proxy.Spec.Type == "LoadBalancer" && len(ips) > 0 {
		return siteFront{addrs: ips, what: "the address the cluster gave Caddy (Service proxy, type LoadBalancer)"}
	}
	var ips []net.IP
	for _, a := range strings.Split(info["traefikAddresses"], ",") {
		if ip := net.ParseIP(strings.TrimSpace(a)); ip != nil {
			ips = append(ips, ip)
		}
	}
	if len(ips) > 0 {
		return siteFront{addrs: ips, what: fmt.Sprintf("the address the cluster gave Traefik, which passes TLS through to Caddy (ConfigMap %s, from sb k8s cluster-setup)", k8s.ClusterInfo)}
	}
	return siteFront{what: "where public DNS sends it; the cluster's address is not verifiable from here", unverifiable: true}
}

const siteReachTimeout = 10 * time.Second

// siteRoots is the trust a visitor on this workstation has: the system's
// authorities, and the authority in the file STATBUS_K8S_SITE_CA names, for
// a site whose certificate a private authority issued (the operator's
// browsers trust it; this workstation's system store may not).
func siteRoots() (*x509.CertPool, error) {
	roots, err := x509.SystemCertPool()
	if err != nil || roots == nil {
		roots = x509.NewCertPool()
	}
	if f := os.Getenv("STATBUS_K8S_SITE_CA"); f != "" {
		data, err := os.ReadFile(f)
		if err != nil {
			return nil, fmt.Errorf("STATBUS_K8S_SITE_CA: %w", err)
		}
		roots.AppendCertsFromPEM(data)
	}
	return roots, nil
}

func siteTLS(domain string, alpn ...string) (*tls.Config, error) {
	roots, err := siteRoots()
	if err != nil {
		return nil, err
	}
	return &tls.Config{ServerName: domain, RootCAs: roots, NextProtos: alpn}, nil
}

// probeSiteHTTPS fetches https://domain/ connected to ip, the certificate
// verified for the name; any answer below 500 is StatBus's Caddy answering.
func probeSiteHTTPS(ip net.IP, domain string) error {
	return probeHTTPSAt(net.JoinHostPort(ip.String(), "443"), domain)
}

func probeHTTPSAt(addr, domain string) error {
	tlsConfig, err := siteTLS(domain)
	if err != nil {
		return err
	}
	dialer := &net.Dialer{Timeout: siteReachTimeout}
	client := &http.Client{Timeout: siteReachTimeout, Transport: &http.Transport{
		TLSClientConfig: tlsConfig,
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, network, addr)
		},
	}}
	resp, err := client.Get("https://" + domain + "/")
	if err != nil {
		return err
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode >= 500 {
		return fmt.Errorf("HTTP status %d", resp.StatusCode)
	}
	return nil
}

// probeSitePostgres connects to ip:5432 as psql does with
// sslnegotiation=direct: TLS first, SNI the site's name, ALPN postgresql
// (Caddy's route matches both), then a startup message. PostgreSQL's reply,
// an authentication request or an error, proves the route reaches the
// database; no credentials are needed.
func probeSitePostgres(ip net.IP, domain string) error {
	return probePostgresAt(net.JoinHostPort(ip.String(), "5432"), domain)
}

func probePostgresAt(addr, domain string) error {
	tlsConfig, err := siteTLS(domain, "postgresql")
	if err != nil {
		return err
	}
	dialer := &net.Dialer{Timeout: siteReachTimeout}
	conn, err := tls.DialWithDialer(dialer, "tcp", addr, tlsConfig)
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close() }()
	_ = conn.SetDeadline(time.Now().Add(siteReachTimeout))
	params := "user\x00statbus_reach_check\x00database\x00statbus_reach_check\x00\x00"
	msg := make([]byte, 8, 8+len(params))
	binary.BigEndian.PutUint32(msg[0:4], uint32(8+len(params)))
	binary.BigEndian.PutUint32(msg[4:8], 196608) // protocol 3.0
	msg = append(msg, params...)
	if _, err := conn.Write(msg); err != nil {
		return err
	}
	reply := make([]byte, 1)
	if _, err := io.ReadFull(conn, reply); err != nil {
		return fmt.Errorf("no PostgreSQL answer after TLS: %w", err)
	}
	if reply[0] != 'R' && reply[0] != 'E' {
		return fmt.Errorf("the answer is not PostgreSQL's (first byte %q)", reply[0])
	}
	return nil
}
