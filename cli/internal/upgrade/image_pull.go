package upgrade

import (
	"fmt"
	"regexp"
	"strings"
	"time"
)

// runImagePull runs one `docker compose --profile all pull` and returns the
// tail of its stderr. It is a variable so tests can stand in for the registry.
var runImagePull = func(projDir string, progress *ProgressLog) (string, error) {
	return runCommandToLogCapture(projDir, 5*time.Minute, progress.File(), "docker-compose", progress.bump, "docker", "compose", "--profile", fullServiceComposeProfile, "pull")
}

// imagePullRetryBound is how long the upgrade keeps retrying a refusal known
// to pass before it gives up and rolls back. Three minutes covers the ghcr.io
// 502s and 'denied' bursts seen on shared IPs (d7w1ff) while keeping the
// read-only window short.
var imagePullRetryBound = 3 * time.Minute

// imagePullRetryWaits are the pauses between attempts; the last one repeats.
var imagePullRetryWaits = []time.Duration{5 * time.Second, 15 * time.Second, 30 * time.Second}

// imagePullSleep and imagePullNow are the clock, replaceable in tests.
var (
	imagePullSleep = time.Sleep
	imagePullNow   = time.Now
)

// registryRefusalPasses matches registry answers that are known to pass:
// an HTTP 5xx from the registry, and 'denied'. 'denied' is only ever transient
// here because the upgrade reaches this pull after verifyArtifacts / the image
// claim gate found every target image's manifest in the registry, and
// StatBus images are public: a lasting 'denied' for an image that exists is
// ghcr.io throttling the host, not a missing image or a missing credential.
var registryRefusalPasses = regexp.MustCompile(`(?i)(\b5\d\d (bad gateway|service unavailable|gateway time-?out|internal server error)\b|status:? 5\d\d\b|error from registry: denied|denied: denied)`)

// registryRefusalLine returns the stderr line that carries the refusal, the
// registry's own words for the log and the rollback reason.
func registryRefusalLine(stderrTail string) string {
	lines := strings.Split(strings.TrimSpace(stderrTail), "\n")
	for i := len(lines) - 1; i >= 0; i-- {
		if registryRefusalPasses.MatchString(lines[i]) {
			return strings.TrimSpace(lines[i])
		}
	}
	if len(lines) > 0 {
		return strings.TrimSpace(lines[len(lines)-1])
	}
	return ""
}

// pullUpgradeImages pulls the target release's images after the handover
// (upgrade step 8), under the retry rule of pullRidingOutRegistryRefusals.
func pullUpgradeImages(projDir string, progress *ProgressLog) (string, error) {
	return pullRidingOutRegistryRefusals(progress, func() (string, error) {
		return runImagePull(projDir, progress)
	})
}

// pullRidingOutRegistryRefusals runs pull until it succeeds or fails in a
// way that will not pass. Every image pull in the upgrade goes through it:
// the pre-stage pull before the swap (pullImagesForCommitShort, also used by
// preDownloadImages) and the post-handover pull (pullUpgradeImages).
//
// Retry rule (d7w1ff): only a registry refusal known to pass is retried, a
// 5xx or 'denied' (see registryRefusalPasses for why 'denied' qualifies), and
// only within imagePullRetryBound from the first attempt; each attempt keeps
// its own timeout inside pull. Every refused attempt is written to the
// upgrade log (when there is one; progress may be nil) in plain words with
// the registry's message. Any other failure (a missing tag, a full disk, a
// timeout) returns at once, as does a refusal still standing at the bound;
// the caller then fails or rolls back the upgrade, and the returned error
// carries the registry's words.
func pullRidingOutRegistryRefusals(progress *ProgressLog, pull func() (string, error)) (string, error) {
	start := imagePullNow()
	for attempt := 1; ; attempt++ {
		stderrTail, err := pull()
		if err == nil {
			if attempt > 1 {
				progress.Write("Pulling updated images ... succeeded on attempt %d", attempt)
			}
			return stderrTail, nil
		}
		if !registryRefusalPasses.MatchString(stderrTail) {
			return stderrTail, err
		}
		refusal := registryRefusalLine(stderrTail)
		progress.Write("The image registry refused the pull (attempt %d): %s", attempt, refusal)
		wait := imagePullRetryWaits[min(attempt-1, len(imagePullRetryWaits)-1)]
		elapsed := imagePullNow().Sub(start)
		if elapsed+wait > imagePullRetryBound {
			progress.Write("  The registry still refused after %d attempts over %s; rolling back.", attempt, formatProgressDuration(elapsed, false))
			return stderrTail, fmt.Errorf("image registry still refused after %d attempts over %s: %s: %w", attempt, elapsed.Round(time.Second), refusal, err)
		}
		progress.Write("  Such refusals usually pass; trying again in %s (giving up after %s).", wait, imagePullRetryBound)
		imagePullSleep(wait)
	}
}
