package upgrade

import (
	"testing"
	"time"
)

// fastPullRetries replaces the retry clock with a fake one that advances by
// each wait, so the bound is exercised without real sleeping.
func fastPullRetries(t *testing.T) {
	t.Helper()
	origSleep, origNow := imagePullSleep, imagePullNow
	now := time.Date(2026, 12, 21, 5, 19, 36, 0, time.UTC)
	imagePullNow = func() time.Time { return now }
	imagePullSleep = func(d time.Duration) { now = now.Add(d) }
	t.Cleanup(func() { imagePullSleep, imagePullNow = origSleep, origNow })
}
