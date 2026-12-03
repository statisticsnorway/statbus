//go:build livedb

package cmd

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/statisticsnorway/statbus/cli/internal/livedbtest"
)

// mwrsva: a seed restore ends by telling PostgREST to reload, through
// reloadPostgrest on the restored database. Listening there, as PostgREST
// does, the reload schema message arrives. The restore wiring itself is
// runSeedRestoreCmd's call after pg_restore and normalizeAllSequences.
func TestMwrsvaSeedRestoreReloadsPostgrest(t *testing.T) {
	root := livedbtest.ProjectDir()
	if root == "" {
		t.Fatal("live-database fixture required (./dev.sh test-livedb)")
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	conn, err := connectInstallDB(root)
	if err != nil {
		t.Fatal(err)
	}
	database := conn.Config().Database
	if !strings.HasPrefix(database, "statbus_livedb_") {
		t.Fatalf("refuse non-owned database %q", database)
	}
	cfg := conn.Config().Copy()
	_ = conn.Close(ctx)
	// A plain listener, as PostgREST is: no notification handler of the
	// install connection's config may consume the messages first.
	cfg.OnNotification = nil
	listener, err := pgx.ConnectConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close(context.Background()) })
	if _, err := listener.Exec(ctx, "LISTEN pgrst"); err != nil {
		t.Fatal(err)
	}

	if err := reloadPostgrest(root, database); err != nil {
		t.Fatal(err)
	}

	var payloads []string
	for len(payloads) < 2 {
		waitCtx, waitCancel := context.WithTimeout(ctx, 10*time.Second)
		n, err := listener.WaitForNotification(waitCtx)
		waitCancel()
		if err != nil || n == nil {
			break
		}
		payloads = append(payloads, n.Payload)
	}
	if strings.Join(payloads, ",") != "reload config,reload schema" {
		t.Fatalf("PostgREST's channel received %q, want reload config then reload schema", payloads)
	}
}
