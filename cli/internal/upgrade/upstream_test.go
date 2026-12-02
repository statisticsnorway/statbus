package upgrade

import (
	"context"
	"errors"
	"net"
	"strings"
	"sync/atomic"
	"testing"
	"time"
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
