package upgrade

import (
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// reconnect-hung-bounded (plan upgrade-resume-structural-whole.md piece #3):
// connect() must BOUND a hung dial+handshake by connectTimeout, so the
// applyNewSbUpgrading reconnect — which the #3 watchdog defers gating during (it is a
// legitimately silent step) — cannot block forever. Before this guard, connStr
// had no connect_timeout and callers passed the service-lifetime ctx (no
// deadline), so a wedged pgx.Connect would ping the watchdog forever (the
// blind-unbounded hole). This drives connect() at a local listener that
// accepts the TCP connection and never answers, so pgx waits for the server's
// reply until the bound fires. The same hang on every network: an unroutable
// address such as 192.0.2.1 hangs on some networks and fails at once with
// "network is unreachable" on others (observed 2026-12-19), which proves
// nothing about the bound.
// with a SHORT connectTimeout and asserts it returns a deadline/timeout error
// promptly instead of hanging. (The handshake-phase bound — a connect that
// dials OK but stalls in the startup/auth exchange — rests on pgconn's
// contextWatcher.Watch(ctx), which closes the conn when the ctx deadline fires
// mid-handshake; that is verified by source inspection, not reachable as a fast
// hermetic unit test.)
func TestConnectBoundedByConnectTimeout(t *testing.T) {
	dir := t.TempDir()
	// A server that accepts and stays silent: the connection hangs in the
	// startup exchange until connectTimeout closes it.
	silent, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer func() { _ = silent.Close() }()
	go func() {
		var held []net.Conn
		defer func() {
			for _, c := range held {
				_ = c.Close()
			}
		}()
		for {
			c, err := silent.Accept()
			if err != nil {
				return
			}
			held = append(held, c)
		}
	}()
	port := silent.Addr().(*net.TCPAddr).Port
	// Minimal .env with the keys connect() requires, pointing at the silent server.
	env := strings.Join([]string{
		"CADDY_DB_BIND_ADDRESS=127.0.0.1",
		fmt.Sprintf("CADDY_DB_PORT=%d", port),
		"POSTGRES_APP_DB=statbus_test",
		"POSTGRES_ADMIN_USER=postgres",
		"POSTGRES_ADMIN_PASSWORD=irrelevant",
		"",
	}, "\n")
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte(env), 0644); err != nil {
		t.Fatalf("write .env: %v", err)
	}

	// Shrink the bound so the test doesn't wait 5 minutes; restore after.
	orig := connectTimeout
	connectTimeout = 300 * time.Millisecond
	defer func() { connectTimeout = orig }()

	d := &Service{projDir: dir}

	// Pass a context with NO deadline — exactly the applyNewSbUpgrading reconnect
	// case. The bound MUST come from connectTimeout inside connect(), not from
	// the caller's ctx.
	done := make(chan error, 1)
	go func() { done <- d.connect(context.Background()) }()

	select {
	case err := <-done:
		if err == nil {
			t.Fatal("connect() to a blackhole address must FAIL (timeout), not succeed")
		}
		// The error should reflect a timeout / deadline — pgx wraps
		// context.DeadlineExceeded into its connection error message.
		msg := err.Error()
		if !strings.Contains(msg, "context deadline exceeded") &&
			!strings.Contains(msg, "timeout") &&
			!strings.Contains(msg, "deadline") {
			t.Errorf("connect() error should indicate a timeout/deadline (connectTimeout bound), got: %v", err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("connect() did NOT return within 10s — connectTimeout is not bounding the dial (the unbounded-reconnect hole is open)")
	}
}

func TestStartupConnectionBudgetIsShorterThanSystemdStartWindow(t *testing.T) {
	if startupConnectTimeout <= 0 || startupConnectTimeout >= 120*time.Second {
		t.Fatalf("startup budget %s must leave room before TimeoutStartSec=120s", startupConnectTimeout)
	}
	if connectTimeout <= 180*time.Second {
		t.Fatalf("active-phase reconnect budget %s must preserve the 180s recovery stall", connectTimeout)
	}
	dir := t.TempDir()
	env := "CADDY_DB_BIND_ADDRESS=127.0.0.1\nCADDY_DB_PORT=1\nPOSTGRES_APP_DB=statbus_test\nPOSTGRES_ADMIN_USER=postgres\nPOSTGRES_ADMIN_PASSWORD=irrelevant\n"
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte(env), 0600); err != nil {
		t.Fatal(err)
	}
	d := &Service{projDir: dir}
	start := time.Now()
	err := d.connectWithBudget(context.Background(), 100*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "100ms budget") {
		t.Fatalf("startup dial should report its own budget: %v", err)
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("startup dial overran short budget: %s", time.Since(start))
	}
}
