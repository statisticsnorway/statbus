package upgrade

import (
	"context"
	"fmt"
	"strings"

	"github.com/statisticsnorway/statbus/cli/internal/compose"
)

// extractImageTag returns the tag suffix from an image reference, or "" if
// the reference has no tag. Examples:
//
//	"ghcr.io/statisticsnorway/statbus-app:9ac0666c" → "9ac0666c"
//	"postgres:18-alpine"                            → "18-alpine"
//	"postgrest/postgrest:v12.2.8"                   → "v12.2.8"
//	"postgres"                                      → ""
//	"registry.example.com:5000/myapp"               → "" (port, not tag)
func extractImageTag(image string) string {
	idx := strings.LastIndex(image, ":")
	if idx < 0 {
		return ""
	}
	tag := image[idx+1:]
	// "host:port/repo" — tag would contain a slash; treat as no tag.
	if strings.Contains(tag, "/") {
		return ""
	}
	return tag
}

// containerCheckResult is the per-service outcome of evaluating a probe.
// Carries the detail used in the log line at the call site.
type containerCheckResult struct {
	Service string
	Image   string
	State   string
	Reason  string // populated only on mismatch; empty on match
}

// versionTrackedServices is the list of services whose container image
// tag the upgrade canary (evaluateContainersAtFlagTarget) requires to
// match the post-upgrade target SHA. Every service in this list MUST
// also be restarted by the upgrade pipeline (step 9's docker compose up
// -d --no-build db, OR step 11's analogous call) — otherwise the canary
// waits forever for a container whose tag the upgrade never touches.
// The TestVersionTrackedAlignedWithUpgradePipeline invariant in
// containers_invariants_test.go asserts this alignment statically.
//
// Cross-reference: step11RestartServices in service.go (the step-11
// docker compose up arg list) MUST contain every entry in this slice
// except "db" (which is restarted at step 9).
//
// "rest" is intentionally absent — postgrest is upstream-pinned to a
// fixed tag (postgrest:v12.2.8 in docker-compose.rest.yml), so its
// image tag never matches CommitSHA[:8] / DisplayName. The expected
// list below INCLUDES "rest" for the state=="running" check; only the
// tag check is suppressed.
var versionTrackedServices = []string{"db", "app", "worker", "proxy"}

// evaluateContainersAtFlagTarget is the pure decision: given the set of
// container statuses returned by docker compose ps and the flag's target
// commit SHA + display name, determine whether the production set is fully
// at the target.
//
// Five services checked:
//   - db, app, worker, proxy: State == "running" AND image tag matches
//     either CommitSHA[:8] (rc.65+ scheme: COMMIT_SHORT = git short SHA)
//     OR DisplayName (rc.55-era scheme: COMMIT_SHORT = release tag —
//     observed on rune, ma, tcc, ug). Both schemes accepted because
//     deployments span eras.
//   - rest: postgrest is upstream-pinned (postgrest:v12.2.8 in the
//     compose file), so only the State == "running" check applies.
//
// Returns (true, nil) when every expected service is present, running,
// and (where applicable) at the right tag. On any deviation, returns
// (false, mismatched) with a human-readable reason per service.
func evaluateContainersAtFlagTarget(statuses []compose.PsEntry, commitSHA, displayName string) (ok bool, mismatched []containerCheckResult) {
	versionTracked := make(map[string]bool, len(versionTrackedServices))
	for _, s := range versionTrackedServices {
		versionTracked[s] = true
	}
	expected := []string{"db", "app", "worker", "proxy", "rest"}

	seen := map[string]compose.PsEntry{}
	for _, s := range statuses {
		seen[s.Service] = s
	}

	sha8 := commitSHA
	if len(sha8) > 8 {
		sha8 = sha8[:8]
	}

	for _, svc := range expected {
		s, found := seen[svc]
		if !found {
			mismatched = append(mismatched, containerCheckResult{Service: svc, Reason: "old version not running, new version not started yet"})
			continue
		}
		if s.State != "running" {
			mismatched = append(mismatched, containerCheckResult{Service: svc, Image: s.Image, State: s.State, Reason: "old version not running, new version not started yet"})
			continue
		}
		if !versionTracked[svc] {
			continue // rest: state-only
		}
		tag := extractImageTag(s.Image)
		if tag != sha8 && tag != displayName {
			mismatched = append(mismatched, containerCheckResult{Service: svc, Image: s.Image, State: s.State, Reason: "old version running, new version not started yet"})
		}
	}
	return len(mismatched) == 0, mismatched
}

func (r containerCheckResult) String() string { return fmt.Sprintf("%s: %s", r.Service, r.Reason) }

// containersAtFlagTarget probes `docker compose ps` and reports whether
// the production container set runs at the flag's target. Used by
// resumeNewSb as a self-heal canary: when the flag is stale but the
// world has actually converged on the target, mark the row completed
// instead of rolling back a successful upgrade.
//
// Failure modes are absorbed into the (false, [...]) result — the caller
// falls through to the existing rollback path when this returns false.
// Docker-only, step 3: image identity; Git impl decides what at-target means
// (doc/design/one-upgrader-inventory.md, "Open for step 3").
// It reads `docker compose ps` without -a, so it does not go through Observe.
func (d *Service) containersAtFlagTarget(ctx context.Context, flag UpgradeFlag) (bool, []containerCheckResult) {
	cmd, buildErr := commandContext(ctx, d.projDir, "docker", "compose", "ps", "--format", "json")
	if buildErr != nil {
		return false, []containerCheckResult{{Service: "docker", Reason: fmt.Sprintf("compose ps refused: %v", buildErr)}}
	}
	prepareCmd(cmd)
	out, stderr, err := commandOutputWithStderr(cmd)
	if err != nil {
		return false, []containerCheckResult{{Service: "docker", Reason: fmt.Sprintf("compose ps failed: %v (stderr: %s)", err, stderr)}}
	}
	statuses, perr := compose.ParsePsJSON(out)
	if perr != nil {
		return false, []containerCheckResult{{Service: "docker", Reason: fmt.Sprintf("parse compose ps json failed: %v", perr)}}
	}
	// compose ps prints a sha256 in Image when a tag display is lost; the
	// container's Config.Image is the authoritative requested reference
	// (STATBUS-436). Every version-tracked service is inspected (only the
	// state-only rest is skipped); anything unprovable is not "at target".
	tracked := make(map[string]bool, len(versionTrackedServices))
	for _, svc := range versionTrackedServices {
		tracked[svc] = true
	}
	for i := range statuses {
		svc := statuses[i].Service
		if !tracked[svc] {
			continue
		}
		unprovable := func(detail string) (bool, []containerCheckResult) {
			return false, []containerCheckResult{{Service: svc, State: statuses[i].State, Reason: "requested image reference unprovable: " + detail}}
		}
		id := strings.TrimSpace(statuses[i].ID)
		if id == "" {
			return unprovable("container has no ID to inspect Docker Config.Image")
		}
		ref, refErr := d.dockerContainerConfigImage(ctx, id)
		switch {
		case refErr != nil:
			return unprovable(fmt.Sprintf("docker inspect Config.Image failed: %v", refErr))
		case ref == "" || strings.ContainsAny(ref, "\n\r \t"):
			return unprovable(fmt.Sprintf("Docker Config.Image is empty or malformed (%q)", ref))
		case strings.HasPrefix(ref, "sha256:"):
			return unprovable(fmt.Sprintf("Docker Config.Image is a bare image ID (%s), not a tagged reference", ref))
		}
		statuses[i].Image = ref
	}
	return evaluateContainersAtFlagTarget(statuses, flag.CommitSHA, flag.Label())
}
