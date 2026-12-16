//go:build livedb

package upgrade

import (
	"context"
	"testing"

	"github.com/jackc/pgx/v5"
)

// shnvkb: a row change a one-shot ./sb upgrade verb makes without an operator
// records the verb itself, so /admin/upgrades shows who scheduled it instead of
// 'unknown' or the upgrade service, and an operator's name still wins.
func TestShnvkbOneShotVerbRecordsItselfAsScheduler(t *testing.T) {
	conn := ac9968Conn(t)
	ctx := context.Background()
	for _, tc := range []struct {
		name, sha, operator, want string
	}{
		{"no operator", "5ff0000000000000000000000000000000000001", "", "./sb upgrade apply"},
		{"operator given", "5ff0000000000000000000000000000000000002", "test-operator", "test-operator"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var id int64
			if err := conn.QueryRow(ctx, `INSERT INTO public.upgrade
			    (commit_sha, committed_at, summary, state, discovered_at, commit_version)
			    VALUES ($1, now(), 'shnvkb fixture', 'available', now(), 'v0.0.0-shnvkb') RETURNING id`,
				tc.sha).Scan(&id); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() {
				_, _ = conn.Exec(context.Background(), "DELETE FROM public.upgrade_state_log WHERE upgrade_id=$1", id)
				_, _ = conn.Exec(context.Background(), "DELETE FROM public.upgrade WHERE id=$1", id)
			})

			d := NewService(findProjDir(t), false, "test", "")
			err := d.runOneShotAs(ctx, "./sb upgrade apply", func(ctx context.Context) error {
				return d.withActorTx(ctx, tc.operator, func(ctx context.Context, tx pgx.Tx) error {
					_, err := tx.Exec(ctx, "UPDATE public.upgrade SET state='scheduled', scheduled_at=now() WHERE id=$1", id)
					return err
				})
			})
			if err != nil {
				t.Fatal(err)
			}
			var got string
			if err := conn.QueryRow(ctx, "SELECT public.scheduled_by(u) FROM public.upgrade u WHERE id=$1", id).Scan(&got); err != nil {
				t.Fatal(err)
			}
			if got != tc.want {
				t.Errorf("scheduled_by = %q, want %q", got, tc.want)
			}
		})
	}
}
