package upgrade

import (
	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// TestMaintenancePathAlignment pins that the writer, the Caddy templates and
// the Compose mount agree on the maintenance folder (maintenance.Dir): the
// upgrader writes the marker at maintenance.MarkerPath, Caddy mounts the
// folder, and nothing else from the host, read-only at
// maintenance.MountTarget, and the @maintenance matcher checks the marker
// there. A split silently disables maintenance mode (STATBUS-089: it was dead
// on every standalone and private box from 2026-04-14 until fixed).
func TestMaintenancePathAlignment(t *testing.T) {
	const repoRoot = "../../.." // cli/internal/upgrade → repo root
	projDir := t.TempDir()

	// 1. The @maintenance file matcher's own root is the mount target and it
	//    tries the marker's name. A bare `file /statbus-maintenance/active`
	//    resolves against the site root (/srv) and never matches
	//    (STATBUS-588); test/caddy-maintenance-route-test.sh proves it on a
	//    real Caddy.
	for _, rel := range []string{
		"caddy/templates/standalone.caddyfile.tmpl",
		"caddy/templates/private.caddyfile.tmpl",
	} {
		body := readRepoFile(t, repoRoot, rel)
		start := strings.Index(body, "@maintenance {")
		if start < 0 {
			t.Errorf("%s: no @maintenance matcher", rel)
			continue
		}
		block := body[start:]
		if end := strings.Index(block, "handle @maintenance"); end > 0 {
			block = block[:end]
		}
		for _, want := range []string{"root " + maintenance.MountTarget, "try_files /" + filepath.Base(maintenance.MarkerPath(projDir))} {
			if !strings.Contains(block, want) {
				t.Errorf("%s: @maintenance file matcher must contain %q so it checks %s", rel, want, maintenance.MarkerContainerPath())
			}
		}
	}

	// 2. Caddy mounts the maintenance folder read-only, and its host mounts
	//    are exactly that folder, the static page, and its own config and data.
	compose := readRepoFile(t, repoRoot, "caddy/docker-compose.yml")
	proxy := compose[strings.Index(compose, "volumes:"):]
	if end := strings.Index(proxy, "environment:"); end > 0 {
		proxy = proxy[:end]
	}
	var hostMounts []string
	for _, line := range strings.Split(proxy, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "- ") {
			hostMounts = append(hostMounts, strings.TrimPrefix(line, "- "))
		}
	}
	want := []string{
		"./config:/etc/caddy:ro",
		"./data:/data",
		"caddy_logs:/var/log/caddy",
		"../" + maintenance.FolderName + ":" + maintenance.MountTarget + ":ro",
		"../ops/maintenance:/maintenance-page:ro",
	}
	if strings.Join(hostMounts, "\n") != strings.Join(want, "\n") {
		t.Errorf("caddy/docker-compose.yml proxy volumes =\n  %s\nwant\n  %s", strings.Join(hostMounts, "\n  "), strings.Join(want, "\n  "))
	}

	// 3. The writer's marker is in the folder the mount exposes.
	if got, want := maintenanceFlagHostPath(projDir), filepath.Join(projDir, maintenance.FolderName, "active"); got != want {
		t.Errorf("marker written at %q, want %q", got, want)
	}
}

// composeMountRe extracts the container-side of each docker-compose volume
// (the absolute path after a ':' — e.g. ":/statbus-tmp" from "../tmp:/statbus-tmp:ro").
// Port lines (":80/tcp") have no '/'-prefixed field, so they never match.
var composeMountRe = regexp.MustCompile(`:(/[^:\s]+)`)

// caddyAbsServePathRe extracts the ABSOLUTE filesystem path a Caddy directive
// serves FROM: `root * <abs>` and the `file <abs>` matcher. try_files is
// EXCLUDED on purpose — its args are resolved RELATIVE to the active `root`
// (e.g. `try_files /maintenance.html` under `root * /maintenance-page`), so it
// is not a standalone mount path; an absolute /home/ in try_files is still
// caught by the /home/ ban below.
var caddyAbsServePathRe = regexp.MustCompile(`(?:root\s+\*|file)\s+(/\S+)`)

// TestCaddyTemplatePathsAreMounted enforces the whole STATBUS-089 bug CLASS (the
// broadened guard): a Caddy template may only serve paths the proxy container
// actually mounts. (1) NO template may reference /home/ — the host home is never
// mounted into the proxy; the three /home/ refs (progress-log root, maintenance
// flag, 503 HTML root) silently 404'd. (2) every absolute root*/file path must
// live under a declared caddy/docker-compose.yml mount target. Scoped to the
// per-instance proxy modes (standalone/private/development) that run
// caddy/docker-compose.yml; public* is the host-level multi-tenant proxy with a
// different compose/mount model.
func TestCaddyTemplatePathsAreMounted(t *testing.T) {
	const repoRoot = "../../.."

	compose := readRepoFile(t, repoRoot, "caddy/docker-compose.yml")
	mounts := map[string]bool{}
	for _, m := range composeMountRe.FindAllStringSubmatch(compose, -1) {
		mounts[m[1]] = true
	}
	if len(mounts) == 0 {
		t.Fatal("parsed no mount targets from caddy/docker-compose.yml")
	}

	for _, mode := range []string{"standalone", "private", "development"} {
		rel := "caddy/templates/" + mode + ".caddyfile.tmpl"
		body := readRepoFile(t, repoRoot, rel)
		for i, raw := range strings.Split(body, "\n") {
			line := strings.TrimSpace(raw)
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			if strings.Contains(line, "/home/") {
				t.Errorf("%s:%d references /home/ — the proxy never mounts the host home (STATBUS-089 bug class): %q", rel, i+1, line)
			}
			m := caddyAbsServePathRe.FindStringSubmatch(line)
			if m == nil {
				continue
			}
			p := m[1]
			mounted := false
			for mt := range mounts {
				if p == mt || strings.HasPrefix(p, mt+"/") {
					mounted = true
					break
				}
			}
			if !mounted {
				t.Errorf("%s:%d serves %q — not under any caddy/docker-compose.yml mount %v; unmounted path is dead in-container",
					rel, i+1, p, sortedKeys(mounts))
			}
		}
	}
}

func sortedKeys(m map[string]bool) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

func readRepoFile(t *testing.T, root, rel string) string {
	t.Helper()
	p := filepath.Join(root, rel)
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatalf("read %s: %v", p, err)
	}
	return string(b)
}
