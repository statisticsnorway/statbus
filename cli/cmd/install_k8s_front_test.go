package cmd

import (
	"context"
	"net"
	"strings"
	"testing"
)

// The front the site's administrator may read: the proxy Service, else the
// Traefik address cluster-setup recorded, else, where neither is visible,
// the name's public resolution, said to be unverifiable from here.
func TestClusterFrontFromWhatTheSiteAdminSees(t *testing.T) {
	f := frontFrom(k8sService{}, map[string]string{"traefikAddresses": "203.0.113.10"})
	if len(f.addrs) != 1 || f.addrs[0].String() != "203.0.113.10" || !strings.Contains(f.what, "cluster-setup") {
		t.Fatalf("recorded Traefik front: %+v", f)
	}
	f = frontFrom(k8sService{}, nil)
	if len(f.addrs) != 0 || !f.unverifiable {
		t.Fatalf("no record: %+v", f)
	}
}

func TestReachSiteWithAnUnverifiableFrontUsesPublicDNS(t *testing.T) {
	dns := net.ParseIP("198.51.100.7")
	var probed net.IP
	r := k8sReach{
		front:    func() (siteFront, error) { return siteFront{what: "not verifiable from here", unverifiable: true}, nil },
		lookup:   func(context.Context, string) ([]net.IP, error) { return []net.IP{dns}, nil },
		https:    func(ip net.IP, _ string) error { probed = ip; return nil },
		postgres: func(net.IP, string) error { return nil },
	}
	if err := r.reachSite("site.example.org"); err != nil || !probed.Equal(dns) {
		t.Fatalf("err %v, probed %v, want the public address %v", err, probed, dns)
	}
}
