package migrate

import (
	"context"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
)

// TestTerminateWorkerSessionsCountsOnlyEndedSessions: --now reports the worker sessions it ended,
// and a session that ended on its own after pg_stat_activity listed it is already where --now
// wants it, so it is neither counted nor warned about. The listing is a per-transaction snapshot,
// so reading it inside a transaction, then ending the session, reproduces the stopped worker whose
// backend exits between the listing and pg_terminate_backend.
// Needs a database: STATBUS_TEST_DSN, e.g. from `./sb psql`'s connection settings.
func TestTerminateWorkerSessionsCountsOnlyEndedSessions(t *testing.T) {
	dsn := os.Getenv("STATBUS_TEST_DSN")
	if dsn == "" {
		t.Skip("STATBUS_TEST_DSN unset")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	worker, err := pgx.Connect(ctx, dsn+" application_name="+workerApplicationName)
	if err != nil {
		t.Fatalf("connect worker: %v", err)
	}
	var workerPID int
	if err := worker.QueryRow(ctx, "SELECT pg_backend_pid()").Scan(&workerPID); err != nil {
		t.Fatalf("worker pid: %v", err)
	}

	var warnings []string
	cfg, err := pgx.ParseConfig(dsn)
	if err != nil {
		t.Fatal(err)
	}
	cfg.OnNotice = func(_ *pgconn.PgConn, n *pgconn.Notice) { warnings = append(warnings, n.Message) }
	migrate, err := pgx.ConnectConfig(ctx, cfg)
	if err != nil {
		t.Fatalf("connect migrate: %v", err)
	}
	defer func() { _ = migrate.Close(ctx) }()

	tx, err := migrate.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	var listed int
	if err := tx.QueryRow(ctx, "SELECT count(*) FROM pg_stat_activity WHERE pid = $1", workerPID).Scan(&listed); err != nil {
		t.Fatal(err)
	}
	if listed != 1 {
		t.Fatalf("worker session listed %d times, want 1", listed)
	}

	// The worker's session ends on its own, and is gone before --now's statement runs.
	_ = worker.Close(ctx)
	observer, err := pgx.Connect(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = observer.Close(ctx) }()
	for {
		var alive bool
		if err := observer.QueryRow(ctx, "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE pid = $1)", workerPID).Scan(&alive); err != nil {
			t.Fatal(err)
		}
		if !alive {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	if _, err := tx.Exec(ctx, quietWorkerTerminationSQL); err != nil {
		t.Fatal(err)
	}
	var ended int
	if err := tx.QueryRow(ctx, terminateWorkerSessionsSQL).Scan(&ended); err != nil {
		t.Fatal(err)
	}
	if ended != 0 || len(warnings) != 0 {
		t.Fatalf("--now reported %d sessions ended with messages %q; want 0 ended and no messages", ended, warnings)
	}
}
