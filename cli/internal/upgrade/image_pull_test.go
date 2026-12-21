package upgrade

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// registryStub stands in for `docker compose pull` against ghcr.io: it answers
// each attempt with the next scripted refusal (as docker prints it on stderr),
// and serves once the script runs out.
type registryStub struct {
	refusals []string
	attempts int
}

func (r *registryStub) pull(_ string, progress *ProgressLog) (string, error) {
	r.attempts++
	if r.attempts <= len(r.refusals) {
		msg := r.refusals[r.attempts-1]
		_, _ = fmt.Fprintf(progress.File(), "E docker-compose %s\n", msg)
		return msg, errors.New("exit status 18")
	}
	_, _ = fmt.Fprintf(progress.File(), "O docker-compose Pulled\n")
	return "", nil
}

const (
	stub502    = "db Error Head \"https://ghcr.io/v2/statisticsnorway/statbus-db/manifests/fb592e82\": received unexpected HTTP status: 502 Bad Gateway"
	stubDenied = "db Error error from registry: denied"
)

func stubProgressLog(t *testing.T) (*ProgressLog, string) {
	t.Helper()
	dir := t.TempDir()
	path := filepath.Join(dir, "upgrade.log")
	f, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = f.Close() })
	return &ProgressLog{projDir: dir, file: f}, path
}

func withRegistryStub(t *testing.T, stub *registryStub) {
	t.Helper()
	orig := runImagePull
	runImagePull = stub.pull
	t.Cleanup(func() { runImagePull = orig })
}

// d7w1ff: a registry that refuses with a 502, then 'denied', then serves:
// the pull completes, and the upgrade log tells each attempt.
func TestImagePullRidesOutBriefRegistryRefusals(t *testing.T) {
	stub := &registryStub{refusals: []string{stub502, stubDenied}}
	withRegistryStub(t, stub)
	fastPullRetries(t)
	progress, logPath := stubProgressLog(t)

	if _, err := pullUpgradeImages(t.TempDir(), progress); err != nil {
		t.Fatalf("pull rolled back on a brief refusal: %v", err)
	}
	if stub.attempts != 3 {
		t.Fatalf("attempts = %d, want 3", stub.attempts)
	}
	log, _ := os.ReadFile(logPath)
	for _, want := range []string{
		"The image registry refused the pull (attempt 1): " + stub502,
		"The image registry refused the pull (attempt 2): " + stubDenied,
		"Pulling updated images ... succeeded on attempt 3",
	} {
		if !strings.Contains(string(log), want) {
			t.Errorf("upgrade log lacks %q:\n%s", want, log)
		}
	}
}

// d7w1ff: a refusal that outlasts the bound still fails the pull (and so rolls
// the upgrade back), with the registry's own words in the error.
func TestImagePullLastingRefusalRollsBackWithRegistryMessage(t *testing.T) {
	refusals := make([]string, 1000)
	for i := range refusals {
		refusals[i] = stubDenied
	}
	stub := &registryStub{refusals: refusals}
	withRegistryStub(t, stub)
	fastPullRetries(t)
	progress, logPath := stubProgressLog(t)

	_, err := pullUpgradeImages(t.TempDir(), progress)
	if err == nil {
		t.Fatal("a lasting refusal let the pull succeed")
	}
	if !strings.Contains(err.Error(), "error from registry: denied") {
		t.Fatalf("error lacks the registry's message: %v", err)
	}
	if stub.attempts < 2 || stub.attempts == len(refusals) {
		t.Fatalf("attempts = %d: want retries within the bound, then a stop", stub.attempts)
	}
	log, _ := os.ReadFile(logPath)
	if !strings.Contains(string(log), "still refused after") {
		t.Errorf("upgrade log does not say the refusals lasted past the bound:\n%s", log)
	}
}

// d7w1ff: a refusal that is not known to pass (here a missing tag) fails on
// the first attempt, as before.
func TestImagePullDoesNotRetryUnknownFailures(t *testing.T) {
	stub := &registryStub{refusals: []string{"db Error manifest unknown"}}
	withRegistryStub(t, stub)
	fastPullRetries(t)
	progress, _ := stubProgressLog(t)
	if _, err := pullUpgradeImages(t.TempDir(), progress); err == nil || stub.attempts != 1 {
		t.Fatalf("err=%v attempts=%d, want failure on attempt 1", err, stub.attempts)
	}
}

func withCommitRegistryStub(t *testing.T, stub *registryStub) {
	t.Helper()
	orig := runCommitImagePull
	runCommitImagePull = func(_, _ string) (string, error) { return stub.pull("", nil) }
	t.Cleanup(func() { runCommitImagePull = orig })
}

// d7w1ff review: executeUpgrade's pre-stage pull (before the swap) rides out
// the same 502-then-denied as the post-handover pull, and logs each attempt.
func TestPreStagePullRidesOutBriefRegistryRefusals(t *testing.T) {
	stub := &registryStub{refusals: []string{stub502, stubDenied}}
	withCommitRegistryStub(t, stub)
	fastPullRetries(t)
	progress, logPath := stubProgressLog(t)
	d := &Service{projDir: t.TempDir()}
	if err := d.pullImagesForCommitShort("fb592e82", progress); err != nil {
		t.Fatalf("pre-stage pull failed the upgrade on a brief refusal: %v", err)
	}
	if stub.attempts != 3 {
		t.Fatalf("attempts = %d, want 3", stub.attempts)
	}
	log, _ := os.ReadFile(logPath)
	for _, want := range []string{
		"The image registry refused the pull (attempt 1): " + stub502,
		"The image registry refused the pull (attempt 2): " + stubDenied,
		"succeeded on attempt 3",
	} {
		if !strings.Contains(string(log), want) {
			t.Errorf("upgrade log lacks %q:\n%s", want, log)
		}
	}
}

// d7w1ff review: a pre-stage refusal past the bound fails with the registry's
// words; preDownloadImages (no progress log) takes the same rule.
func TestPreStagePullLastingRefusalFailsWithRegistryMessage(t *testing.T) {
	refusals := make([]string, 1000)
	for i := range refusals {
		refusals[i] = stubDenied
	}
	stub := &registryStub{refusals: refusals}
	withCommitRegistryStub(t, stub)
	fastPullRetries(t)
	d := &Service{projDir: t.TempDir()}
	err := d.pullImagesForCommitShort("fb592e82", nil)
	if err == nil || !strings.Contains(err.Error(), "error from registry: denied") {
		t.Fatalf("err = %v, want the registry's refusal", err)
	}
	if stub.attempts < 2 || stub.attempts == len(refusals) {
		t.Fatalf("attempts = %d: want retries within the bound, then a stop", stub.attempts)
	}
}
