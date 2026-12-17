package upgrade

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/statisticsnorway/statbus/cli/internal/dbroles"
)

// The daemon must make the database role passwords equal to .env after the
// database is up and before its first connection, on both connect entrypoints.
// Without it, a volume that outlived its .env.credentials rejects every login
// and the unit never reaches READY=1 (Finland, step 17 timeout).
func TestDaemonSyncsRolePasswordsBeforeFirstConnect(t *testing.T) {
	run := funcBody(t, "service.go", "func (d *Service) Run(")
	up := strings.Index(run, "ensureDatabaseForBoot(ctx, bootFlag, d.EnsureDBUp, d.StartDatabaseRouteServingMayRun)")
	sync := strings.Index(run, "d.syncRolePasswordsBeforeConnect(ctx)")
	conn := strings.Index(run, "d.connectWithBudget(ctx, startupConnectTimeout)")
	if up < 0 || sync < 0 || conn < 0 || up > sync || sync > conn {
		t.Fatalf("Run must select its boot DB strategy, then syncRolePasswordsBeforeConnect, then connect (positions %d, %d, %d)", up, sync, conn)
	}
	inline := funcBody(t, "service.go", "func (d *Service) LoadConfigAndConnect(")
	sync = strings.Index(inline, "d.syncRolePasswordsBeforeConnect(ctx)")
	conn = strings.Index(inline, "d.connect(ctx)")
	if sync < 0 || conn < 0 || sync > conn {
		t.Fatal("LoadConfigAndConnect must sync role passwords before connect")
	}
}

func TestSyncRolePasswordsBeforeConnectNeverFailsTheBoot(t *testing.T) {
	old := syncRolePasswords
	t.Cleanup(func() { syncRolePasswords = old })
	d := &Service{projDir: t.TempDir()}

	var calledWith string
	syncRolePasswords = func(_ context.Context, dir string, _ dbroles.Runner) ([]dbroles.Mismatch, error) {
		calledWith = dir
		return []dbroles.Mismatch{{Role: "authenticator", Reason: "differs"}, {Role: "postgres", Reason: "differs"}}, nil
	}
	d.syncRolePasswordsBeforeConnect(context.Background())
	if calledWith != d.projDir {
		t.Fatalf("synced %q, want %q", calledWith, d.projDir)
	}

	syncRolePasswords = func(context.Context, string, dbroles.Runner) ([]dbroles.Mismatch, error) {
		return nil, errors.New("db container not running")
	}
	d.syncRolePasswordsBeforeConnect(context.Background()) // must return, not panic or exit
}

// adminPsqlRuntime is a runtime whose admin psql records what it ran; every
// other Runtime method is unused here.
type adminPsqlRuntime struct {
	Runtime
	ran *[]string
}

func (r adminPsqlRuntime) AdminPsql() dbroles.Runner {
	return func(_ context.Context, t dbroles.Target, stdin string) (string, error) {
		*r.ran = append(*r.ran, t.AdminUser+": "+stdin)
		return "", errors.New("psql reached")
	}
}

// The sync reaches the database through the runtime the service drives (in
// the upgrader pod the Kubernetes exec API on db-0, which has no docker), so
// the pod repairs drifted passwords as a server does (6jckre).
func TestSyncRolePasswordsRunsThroughTheRuntime(t *testing.T) {
	dir := t.TempDir()
	env := "POSTGRES_ADMIN_USER=postgres\nPOSTGRES_ADMIN_PASSWORD=a\nPOSTGRES_APP_USER=statbus\nPOSTGRES_APP_PASSWORD=b\n" +
		"POSTGRES_AUTHENTICATOR_PASSWORD=c\nPOSTGRES_NOTIFY_USER=notify\nPOSTGRES_NOTIFY_PASSWORD=d\n"
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte(env), 0o600); err != nil {
		t.Fatal(err)
	}
	var ran []string
	d := &Service{projDir: dir}
	d.UseRuntime(adminPsqlRuntime{ran: &ran})

	_, err := d.SyncRolePasswords(context.Background())
	if err == nil || !strings.Contains(err.Error(), "psql reached") {
		t.Fatalf("error %v, want the runtime's psql result", err)
	}
	if len(ran) != 1 || !strings.HasPrefix(ran[0], "postgres: ") || !strings.Contains(ran[0], "pg_authid") {
		t.Fatalf("the runtime's admin psql ran %q, want the verifier query as postgres", ran)
	}
}
