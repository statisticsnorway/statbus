package upgrade

import (
	"bufio"
	"context"
	"fmt"
	"github.com/statisticsnorway/statbus/cli/internal/platform"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

// UpstreamReleaseHost is where release tags are fetched from (git fetch of the
// origin remote). A box that cannot open a connection to it cannot discover
// releases.
const UpstreamReleaseHost = "github.com:443"

// UpstreamReleaseRepositoryHost is the host:port of the repository release
// tags are fetched from, OriginURL: the site's own Git mirror when
// STATBUS_REPOSITORY names one (cdmzy6), else UpstreamReleaseHost. A site
// with a mirror reaches nothing on github.com, so its probe asks the mirror.
func UpstreamReleaseRepositoryHost() string {
	origin := OriginURL()
	// Git's scp-like form, [user@]host:path, is ssh on port 22.
	if !strings.Contains(origin, "://") {
		if hostPart, _, ok := strings.Cut(origin, ":"); ok {
			if _, host, found := strings.Cut(hostPart, "@"); found {
				hostPart = host
			}
			if hostPart != "" && !strings.Contains(hostPart, "/") {
				return net.JoinHostPort(hostPart, "22")
			}
		}
	}
	u, err := url.Parse(origin)
	if err != nil || u.Hostname() == "" {
		return UpstreamReleaseHost
	}
	if u.Port() != "" {
		return u.Host
	}
	port := map[string]string{"http": "80", "ssh": "22", "git": "9418"}[u.Scheme]
	if port == "" {
		port = "443"
	}
	return net.JoinHostPort(u.Hostname(), port)
}

// UpstreamImageHost is where an upgrade downloads its ./sb binary and images.
const UpstreamImageHost = "ghcr.io:443"

// UpstreamImageRegistryHost is the host:port of the configured image
// registry: in the upgrader pod STATBUS_REGISTRY (the chart value registry,
// the site's mirror when it has one), else UpstreamImageHost, as on a
// server, which sets no STATBUS_REGISTRY (as OriginURL).
func UpstreamImageRegistryHost() string {
	if !platform.InUpgraderPod() {
		return UpstreamImageHost
	}
	registry := os.Getenv("STATBUS_REGISTRY")
	if registry == "" {
		return UpstreamImageHost
	}
	host, _, _ := strings.Cut(registry, "/")
	if _, _, err := net.SplitHostPort(host); err != nil {
		host = net.JoinHostPort(host, "443")
	}
	return host
}

// upstreamDialTimeout bounds one reachability probe. A box whose firewall
// silently drops packets would otherwise wait for the TCP connect timeout of
// the tool that needs the network (minutes), long past the service's
// WatchdogSec; a refusing firewall answers within milliseconds either way.
var upstreamDialTimeout = 10 * time.Second

// dialUpstream opens the probe connection the way git and the HTTP clients
// reach address: through the proxy the environment names for it
// (HTTPS_PROXY/NO_PROXY, as on a Kubernetes site behind its egress proxy),
// else directly. Tests replace it.
var dialUpstream = func(ctx context.Context, address string) (net.Conn, error) {
	proxy, err := upstreamProxy(address)
	if err != nil {
		return nil, err
	}
	var d net.Dialer
	if proxy == nil {
		return d.DialContext(ctx, "tcp", address)
	}
	return dialThroughProxy(ctx, &d, proxy, address)
}

// upstreamProxyFunc is the environment's proxy choice for a URL (re-read on
// each call so tests can set it).
var upstreamProxyFunc = func(u *url.URL) (*url.URL, error) {
	return http.ProxyFromEnvironment(&http.Request{URL: u})
}

// upstreamProxy is the proxy for an HTTPS connection to address, nil for none.
func upstreamProxy(address string) (*url.URL, error) {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return nil, err
	}
	scheme := "https"
	if port == "80" {
		scheme = "http"
	}
	return upstreamProxyFunc(&url.URL{Scheme: scheme, Host: net.JoinHostPort(host, port)})
}

// dialThroughProxy opens a tunnel to address with HTTP CONNECT: the proxy's
// 200 means address accepted the connection, as a direct dial would.
func dialThroughProxy(ctx context.Context, d *net.Dialer, proxy *url.URL, address string) (net.Conn, error) {
	proxyAddr := proxy.Host
	if proxy.Port() == "" {
		proxyAddr = net.JoinHostPort(proxy.Hostname(), "80")
	}
	conn, err := d.DialContext(ctx, "tcp", proxyAddr)
	if err != nil {
		return nil, fmt.Errorf("proxy %s: %w", proxyAddr, err)
	}
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}
	req := &http.Request{Method: http.MethodConnect, URL: &url.URL{Opaque: address}, Host: address, Header: http.Header{}}
	if u := proxy.User; u != nil {
		p, _ := u.Password()
		req.SetBasicAuth(u.Username(), p)
		req.Header.Set("Proxy-Authorization", req.Header.Get("Authorization"))
		req.Header.Del("Authorization")
	}
	if err := req.Write(conn); err != nil {
		_ = conn.Close()
		return nil, fmt.Errorf("proxy %s: %w", proxyAddr, err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(conn), req)
	if err != nil {
		_ = conn.Close()
		return nil, fmt.Errorf("proxy %s: %w", proxyAddr, err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		_ = conn.Close()
		return nil, fmt.Errorf("proxy %s refused the connection: %s", proxyAddr, resp.Status)
	}
	_ = conn.SetDeadline(time.Time{})
	return conn, nil
}

// UpstreamUnreachableError says which host a probe could not reach and why.
// Its text is what the admin page and the upgrade row show to the operator,
// so it names the host and the action, not the mechanism.
type UpstreamUnreachableError struct {
	Host string
	Err  error
}

func (e *UpstreamUnreachableError) Error() string {
	host := strings.TrimSuffix(e.Host, ":443")
	return fmt.Sprintf("cannot reach %s: this server has no connection to the internet (%v)", host, e.Err)
}

func (e *UpstreamUnreachableError) Unwrap() error { return e.Err }

// ProbeUpstream checks that each host accepts a TCP connection, each within
// upstreamDialTimeout, and returns an *UpstreamUnreachableError for the first
// one that does not. It is how the upgrade service learns, in seconds, that
// the internet is cut, before it starts work that would hang on it.
func ProbeUpstream(ctx context.Context, hosts ...string) error {
	for _, host := range hosts {
		dialCtx, cancel := context.WithTimeout(ctx, upstreamDialTimeout)
		conn, err := dialUpstream(dialCtx, host)
		cancel()
		if err != nil {
			if dialCtx.Err() == context.DeadlineExceeded {
				err = fmt.Errorf("no answer within %s", upstreamDialTimeout)
			}
			return &UpstreamUnreachableError{Host: host, Err: err}
		}
		_ = conn.Close()
	}
	return nil
}

// waitWithHeartbeat runs work on its own goroutine and, while it runs, calls
// beat every interval from the calling goroutine. The upgrade service's main
// goroutine owns the systemd watchdog heartbeat; work that waits on the network
// (git fetch has a timeout of minutes) runs through here so the main goroutine
// stays visibly alive for exactly as long as that bounded work takes. work must
// bound itself: this waits for it to return.
func waitWithHeartbeat(work func(), beat func(), interval time.Duration) {
	done := make(chan struct{})
	go func() {
		defer close(done)
		work()
	}()
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-done:
			return
		case <-ticker.C:
			beat()
		}
	}
}

// discoverTagsViaGit is DiscoverTagsViaGit; tests replace it.
var discoverTagsViaGit = DiscoverTagsViaGit

// fetchReleaseTags is discovery's network step: probe the release host, then
// git fetch the tags while beat keeps the caller's watchdog heartbeat going.
// Offline it answers with *UpstreamUnreachableError within the probe bound and
// never starts the fetch.
func fetchReleaseTags(ctx context.Context, projDir string, beat func()) ([]GitTag, error) {
	if err := ProbeUpstream(ctx, UpstreamReleaseRepositoryHost()); err != nil {
		return nil, err
	}
	var tags []GitTag
	var err error
	waitWithHeartbeat(func() { tags, err = discoverTagsViaGit(projDir) }, beat, 30*time.Second)
	return tags, err
}

// stampDiscoverOutcome records how a discovery pass ended for the admin page:
// upgrade_last_discover_at always (the Check button waits for it to move), and
// upgrade_last_discover_error holding the reason a pass could not finish, such
// as "cannot reach github.com: ...", removed again by the next pass that does.
// Best-effort: observability writes never block the service's main path.
func (d *Service) stampDiscoverOutcome(ctx context.Context, discoverErr error) {
	_ = d.execObserved(ctx, "discover: stamp upgrade_last_discover_at",
		`INSERT INTO public.system_info (key, value, updated_at)
		 VALUES ('upgrade_last_discover_at', now()::text, now())
		 ON CONFLICT (key) DO UPDATE
		   SET value = EXCLUDED.value, updated_at = EXCLUDED.updated_at`)
	if discoverErr == nil {
		_ = d.execObserved(ctx, "discover: clear upgrade_last_discover_error",
			`DELETE FROM public.system_info WHERE key = 'upgrade_last_discover_error'`)
		return
	}
	_ = d.execObserved(ctx, "discover: stamp upgrade_last_discover_error",
		`INSERT INTO public.system_info (key, value, updated_at)
		 VALUES ('upgrade_last_discover_error', $1, now())
		 ON CONFLICT (key) DO UPDATE
		   SET value = EXCLUDED.value, updated_at = EXCLUDED.updated_at`,
		discoverErr.Error())
}

// failScheduledUnreachable ends a scheduled upgrade that cannot start because
// this server cannot reach the internet: the row becomes failed with the
// reason and what to do, so nothing starts later by itself. The person who
// scheduled it schedules it again once the internet is back.
func (d *Service) failScheduledUnreachable(ctx context.Context, id int, cause error) {
	reason := fmt.Sprintf("Not started: %v. Restore this server's internet access, then schedule the upgrade again.", cause)
	fmt.Printf("Scheduled upgrade id=%d: %s\n", id, reason)
	_ = d.execObserved(ctx, "fail scheduled upgrade without internet",
		`UPDATE public.upgrade
		    SET state = 'failed', started_at = clock_timestamp(), error = $2
		  WHERE id = $1 AND state = 'scheduled'`,
		id, reason)
}
