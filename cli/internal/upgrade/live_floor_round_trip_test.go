//go:build livedb

package upgrade

import (
	"context"
	"testing"
	"time"
)

// keepStateLogCaptureAcrossFloorRoundTrip restores public.upgrade_state_log_capture
// after a test that replays the 20260907120000 floor migration down and up.
// That round trip writes the function as it stood in September 2026, and later
// migrations that redefined it do not run again, so every later test in the
// package would read state-log actors through the old trigger (shnvkb's test
// read 'unknown' where the current trigger records './sb upgrade apply').
func keepStateLogCaptureAcrossFloorRoundTrip(t *testing.T, projDir string) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	s := NewService(projDir, false, "test", "")
	if err := s.LoadConfigAndConnect(ctx); err != nil {
		t.Fatalf("read upgrade_state_log_capture before the floor round trip: %v", err)
	}
	var def string
	err := s.queryConn.QueryRow(ctx, "SELECT pg_get_functiondef('public.upgrade_state_log_capture'::regproc)").Scan(&def)
	s.Close()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		s := NewService(projDir, false, "test", "")
		if err := s.LoadConfigAndConnect(ctx); err != nil {
			t.Errorf("restore upgrade_state_log_capture after the floor round trip: %v", err)
			return
		}
		defer s.Close()
		if _, err := s.queryConn.Exec(ctx, def); err != nil {
			t.Errorf("restore upgrade_state_log_capture after the floor round trip: %v", err)
		}
	})
}
