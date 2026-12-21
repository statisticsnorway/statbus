package upgrade

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/platform"
)

// A firewall that silently drops packets: the dial never answers. The probe
// must give up within its own bound, name the host, and say the server has no
// internet, so the service records that instead of hanging past WatchdogSec.
func TestProbeUpstreamDroppedAnswersWithinItsBound(t *testing.T) {
	restoreDial, restoreTimeout := dialUpstream, upstreamDialTimeout
	t.Cleanup(func() { dialUpstream, upstreamDialTimeout = restoreDial, restoreTimeout })
	upstreamDialTimeout = 50 * time.Millisecond
	dialUpstream = func(ctx context.Context, address string) (net.Conn, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}

	start := time.Now()
	err := ProbeUpstream(context.Background(), UpstreamReleaseHost)
	elapsed := time.Since(start)

	var unreachable *UpstreamUnreachableError
	if !errors.As(err, &unreachable) {
		t.Fatalf("ProbeUpstream = %v, want *UpstreamUnreachableError", err)
	}
	if unreachable.Host != UpstreamReleaseHost {
		t.Fatalf("Host = %q, want %q", unreachable.Host, UpstreamReleaseHost)
	}
	if got := err.Error(); !strings.HasPrefix(got, "cannot reach github.com: this server has no connection to the internet") {
		t.Fatalf("message = %q", got)
	}
	if elapsed > time.Second {
		t.Fatalf("probe took %s, want about its 50ms bound", elapsed)
	}
}

// A firewall that rejects: the dial fails at once, and the probe reports the
// first host it could not reach without trying the rest.
func TestProbeUpstreamRejectedNamesFirstUnreachableHost(t *testing.T) {
	restoreDial := dialUpstream
	t.Cleanup(func() { dialUpstream = restoreDial })
	var dialed []string
	dialUpstream = func(ctx context.Context, address string) (net.Conn, error) {
		dialed = append(dialed, address)
		if address == UpstreamImageHost {
			return nil, errors.New("connection refused")
		}
		client, server := net.Pipe()
		_ = server.Close()
		return client, nil
	}

	err := ProbeUpstream(context.Background(), UpstreamReleaseHost, UpstreamImageHost)

	var unreachable *UpstreamUnreachableError
	if !errors.As(err, &unreachable) || unreachable.Host != UpstreamImageHost {
		t.Fatalf("ProbeUpstream = %v, want unreachable %s", err, UpstreamImageHost)
	}
	if len(dialed) != 2 {
		t.Fatalf("dialed %v, want both hosts in order", dialed)
	}
	if err := ProbeUpstream(context.Background(), UpstreamReleaseHost); err != nil {
		t.Fatalf("reachable host: ProbeUpstream = %v, want nil", err)
	}
}

// Work that waits on the network runs beside the main goroutine, which keeps
// beating while it waits and returns once the work is done.
func TestWaitWithHeartbeatBeatsWhileWorkRuns(t *testing.T) {
	var beats atomic.Int32
	release := make(chan struct{})
	finished := make(chan struct{})
	go func() {
		waitWithHeartbeat(func() { <-release }, func() { beats.Add(1) }, 5*time.Millisecond)
		close(finished)
	}()

	deadline := time.Now().Add(2 * time.Second)
	for beats.Load() < 3 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if beats.Load() < 3 {
		t.Fatalf("beats = %d while work blocked, want at least 3", beats.Load())
	}
	close(release)
	select {
	case <-finished:
	case <-time.After(2 * time.Second):
		t.Fatal("waitWithHeartbeat did not return after the work finished")
	}
}

// Discovery offline answers with the unreachable error within the probe bound
// and never starts git fetch (which would wait minutes on a dropping firewall).
func TestFetchReleaseTagsOfflineFailsFastWithoutFetching(t *testing.T) {
	restoreDial, restoreTimeout, restoreFetch := dialUpstream, upstreamDialTimeout, discoverTagsViaGit
	t.Cleanup(func() {
		dialUpstream, upstreamDialTimeout, discoverTagsViaGit = restoreDial, restoreTimeout, restoreFetch
	})
	upstreamDialTimeout = 50 * time.Millisecond
	dialUpstream = func(ctx context.Context, address string) (net.Conn, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	}
	fetched := false
	discoverTagsViaGit = func(string) ([]GitTag, error) {
		fetched = true
		return nil, nil
	}

	start := time.Now()
	_, err := fetchReleaseTags(context.Background(), t.TempDir(), func() {})

	var unreachable *UpstreamUnreachableError
	if !errors.As(err, &unreachable) {
		t.Fatalf("fetchReleaseTags = %v, want *UpstreamUnreachableError", err)
	}
	if fetched {
		t.Fatal("git fetch ran although the release host is unreachable")
	}
	if elapsed := time.Since(start); elapsed > time.Second {
		t.Fatalf("took %s, want about the 50ms probe bound", elapsed)
	}
}

// Behind a proxy the environment names (HTTPS_PROXY/NO_PROXY), on a server
// as on a Kubernetes site behind its egress proxy, the probe asks the proxy
// for a tunnel to the host, as git does, and the proxy's answer is the
// reachability verdict. A server used to dial directly; since the probe
// follows the proxy, a server behind one probes the path git takes.
func TestServerProbeUpstreamGoesThroughTheEnvironmentProxy(t *testing.T) {
	t.Setenv(platform.PodVariable, "")
	var asked []string
	allow := true
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = ln.Close() }()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			req, err := http.ReadRequest(bufio.NewReader(c))
			if err == nil {
				asked = append(asked, req.Method+" "+req.Host)
				if allow {
					_, _ = fmt.Fprint(c, "HTTP/1.1 200 Connection established\r\n\r\n")
				} else {
					_, _ = fmt.Fprint(c, "HTTP/1.1 403 Access violation\r\n\r\n")
				}
			}
			_ = c.Close()
		}
	}()
	proxy, _ := url.Parse("http://" + ln.Addr().String())
	old := upstreamProxyFunc
	upstreamProxyFunc = func(u *url.URL) (*url.URL, error) { return proxy, nil }
	defer func() { upstreamProxyFunc = old }()

	if err := ProbeUpstream(context.Background(), UpstreamReleaseHost); err != nil {
		t.Fatalf("proxy allows github.com: %v", err)
	}
	if len(asked) != 1 || asked[0] != "CONNECT github.com:443" {
		t.Fatalf("proxy was asked %v, want [CONNECT github.com:443]", asked)
	}
	allow = false
	err = ProbeUpstream(context.Background(), UpstreamReleaseHost)
	var unreachable *UpstreamUnreachableError
	if !errors.As(err, &unreachable) || unreachable.Host != UpstreamReleaseHost {
		t.Fatalf("proxy refuses: got %v, want UpstreamUnreachableError for github.com", err)
	}
}

// The probed image host is the configured registry: ghcr.io on a server,
// the site's registry (STATBUS_REGISTRY) on a Kubernetes site.
func TestUpstreamImageRegistryHostFollowsConfiguration(t *testing.T) {
	for registry, want := range map[string]string{
		"":                                      "ghcr.io:443",
		"ghcr.io/statisticsnorway":              "ghcr.io:443",
		"10.0.0.5:30500/ghcr/statisticsnorway":  "10.0.0.5:30500",
		"registry.example.org/statisticsnorway": "registry.example.org:443",
	} {
		t.Setenv("STATBUS_REGISTRY", registry)
		t.Setenv(platform.PodVariable, platform.PodValue)
		if got := UpstreamImageRegistryHost(); got != want {
			t.Errorf("STATBUS_REGISTRY=%q: %s, want %s", registry, got, want)
		}
	}
}

// A server probes ghcr.io whatever STATBUS_REGISTRY its environment holds:
// the variable is the Kubernetes chart's, as STATBUS_REPOSITORY (OriginURL).
func TestServerUpstreamImageRegistryHostIsGhcr(t *testing.T) {
	t.Setenv(platform.PodVariable, "")
	t.Setenv("STATBUS_REGISTRY", "registry.example.org/statisticsnorway")
	if got := UpstreamImageRegistryHost(); got != UpstreamImageHost {
		t.Fatalf("server with STATBUS_REGISTRY set: %s, want %s", got, UpstreamImageHost)
	}
}

// The probed release host is the host of the repository the checkout
// fetches from: github.com on a server, the site's own Git mirror
// (STATBUS_REPOSITORY) on a Kubernetes site that has one (cdmzy6).
func TestUpstreamReleaseRepositoryHostFollowsConfiguration(t *testing.T) {
	for repository, want := range map[string]string{
		"": "github.com:443",
		"https://github.com/statisticsnorway/statbus.git":                "github.com:443",
		"http://soft-serve-http.git.svc.cluster.local:23232/statbus.git": "soft-serve-http.git.svc.cluster.local:23232",
		"http://git.example.org/statbus.git":                             "git.example.org:80",
		"ssh://git@git.example.org/statbus.git":                          "git.example.org:22",
		"git@git.example.org:statbus/statbus.git":                        "git.example.org:22",
	} {
		t.Setenv("STATBUS_REPOSITORY", repository)
		t.Setenv("STATBUS_PLATFORM", "kubernetes")
		if got := UpstreamReleaseRepositoryHost(); got != want {
			t.Errorf("STATBUS_REPOSITORY=%q: %s, want %s", repository, got, want)
		}
	}
}
