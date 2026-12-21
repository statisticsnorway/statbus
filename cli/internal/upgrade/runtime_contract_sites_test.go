package upgrade

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	rc "github.com/statisticsnorway/statbus/cli/internal/upgrade/runtimecontract"
)

// siteRecorder is the runtime a driven call site runs on: every call goes to
// the inner runtime, and each Desired the site passes to Apply is kept.
type siteRecorder struct {
	Runtime
	applied []Desired
}

func (r *siteRecorder) Apply(ctx context.Context, desired Desired) error {
	r.applied = append(r.applied, desired)
	return r.Runtime.Apply(ctx, desired)
}

// siteDriver calls the Service method that holds a contract case's call site
// and returns the Desireds it passed to Apply.
type siteDriver func(t *testing.T, c rc.Case) []Desired

// overContractShim drives call on a Service whose runtime is the contract's
// docker shim in the case's world.
func overContractShim(call func(ctx context.Context, d *Service, progress *ProgressLog)) siteDriver {
	return func(t *testing.T, c rc.Case) []Desired {
		inner, _ := dockerContract(t, c.World)
		rec := &siteRecorder{Runtime: inner}
		d := &Service{projDir: inner.projDir, rt: rec}
		progress, _ := sourceStackTestProgress(t, inner.projDir)
		ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
		defer cancel()
		func() {
			// The steps after Apply (failUpgrade, reconnect) need a database
			// this test has none of; the site's Desired is already kept. A
			// panic before Apply leaves applied empty, which the caller's
			// "want 1 Desired" check reports, so recover hides nothing.
			defer func() { _ = recover() }()
			call(ctx, d, progress)
		}()
		return rec.applied
	}
}

// siteDrivers are the call sites whose SiteProof is "driven", keyed by
// Site and, where one site serves two cases, Name.
var siteDrivers = map[string]siteDriver{
	"service.go:14110": overContractShim(func(_ context.Context, d *Service, p *ProgressLog) { _ = d.stopAndVerifyRecoveryClients(p) }),
	"exec.go:415":      overContractShim(func(_ context.Context, d *Service, _ *ProgressLog) { _ = d.pullImagesForCommitShort("abcd1234") }),
	"service.go:10935": overContractShim(func(ctx context.Context, d *Service, p *ProgressLog) { _ = d.convergeSourceDatabaseContainer(ctx, p) }),
	"exec.go:1416":     overContractShim(func(ctx context.Context, d *Service, _ *ProgressLog) { _ = d.EnsureDBUpWithin(ctx, 60*time.Second) }),
	"service.go:13193/restart the clients after a failed client stop": overContractShim(func(ctx context.Context, d *Service, p *ProgressLog) {
		d.abortFailedPreBackupStop(ctx, 1, "application-stop", "could not stop application services before backup", []string{"app", "worker", "rest"}, p)
	}),
	"service.go:13193/restart the clients and database after a failed database stop": overContractShim(func(ctx context.Context, d *Service, p *ProgressLog) {
		d.abortFailedPreBackupStop(ctx, 1, "database-stop", "could not stop the database before backup", []string{"app", "worker", "rest", "db"}, p)
	}),
	"exec.go:2548": overContractShim(func(ctx context.Context, d *Service, _ *ProgressLog) { _ = d.StartServingServices(ctx) }),
	"exec.go:1522": overContractShim(func(ctx context.Context, d *Service, _ *ProgressLog) { _ = d.startDatabaseAndItsProxy(ctx) }),
	// The park starts first prove the existing containers' era, which needs
	// a git tree and container identities: they run over the park tests'
	// shim, and their Desired is then replayed over the contract shim.
	"service.go:9793": func(t *testing.T, _ rc.Case) []Desired {
		git := newGitRepoFixture(t)
		installParkedTargetDockerShim(t, git.newSHA[:8], map[string]string{"app": "exited", "worker": "exited", "rest": "exited", "proxy": "exited"}, false)
		d := &Service{projDir: git.dir}
		rec := &siteRecorder{Runtime: d.docker()}
		d.rt = rec
		progress, _ := sourceStackTestProgress(t, git.dir)
		if err := d.startExistingTargetServingTier(context.Background(), git.newSHA, progress); err != nil {
			t.Fatalf("startExistingTargetServingTier: %v", err)
		}
		return rec.applied
	},
	"service.go:9886": func(t *testing.T, _ rc.Case) []Desired {
		git := newGitRepoFixture(t)
		sourceTag := git.oldSHA[:8]
		installParkedTargetDockerShim(t, git.newSHA[:8], map[string]string{"app": "exited", "worker": "exited", "rest": "exited", "proxy": "exited"}, false)
		t.Setenv("STATBUS_TEST_CONTAINER_TAG", sourceTag)
		t.Setenv("STATBUS_TEST_APP_CONTAINER_ID", servingEraTestImageID('1'))
		t.Setenv("STATBUS_TEST_WORKER_CONTAINER_ID", servingEraTestImageID('2'))
		t.Setenv("STATBUS_TEST_REST_CONTAINER_ID", servingEraTestImageID('3'))
		t.Setenv("STATBUS_TEST_PROXY_CONTAINER_ID", servingEraTestImageID('4'))
		writeParkedSourceIdentityFlag(t, git.dir, git.newSHA, sourceTag)
		d, _, _ := parkedSourceOperabilityService(t, git.dir)
		rec := &siteRecorder{Runtime: d.docker()}
		d.rt = rec
		progress, _ := sourceStackTestProgress(t, git.dir)
		if err := d.startExistingSourceServingTier(context.Background(), git.newSHA, progress); err != nil {
			t.Fatalf("startExistingSourceServingTier: %v", err)
		}
		return rec.applied
	},
}

// TestRuntimeContractSites ties each contract case to its call site. A
// "driven" site's Service method is called, and the one Desired it passes
// to Apply, run over the contract's docker shim in the case's world, gives
// exactly the case's DockerArgv. A named site's test exists in this package.
func TestRuntimeContractSites(t *testing.T) {
	testFiles, err := filepath.Glob(filepath.Join(thisRepoFile(t, "cli/internal/upgrade"), "*_test.go"))
	if err != nil || len(testFiles) == 0 {
		t.Fatalf("list this package's tests: %v", err)
	}
	for _, c := range rc.Cases {
		if c.Site == "" {
			continue
		}
		t.Run(c.Site+"/"+c.Name, func(t *testing.T) {
			switch c.SiteProof {
			case "read":
				return
			case "driven":
			default:
				// A named test proves the site only if its body asserts each of
				// the case's docker lines, as the flow's own shim log records them.
				head := "\nfunc " + c.SiteProof + "(t *testing.T) {"
				for _, f := range testFiles {
					src, err := os.ReadFile(f)
					if err != nil {
						continue
					}
					_, body, found := strings.Cut(string(src), head)
					if !found {
						continue
					}
					body, _, _ = strings.Cut(body, "\n}\n")
					if strings.HasPrefix(string(src), "//go:build livedb") {
						t.Logf("named proof %s is livedb-only: a plain go test does not run it; ./dev.sh test-livedb does", c.SiteProof)
					}
					for _, argv := range c.DockerArgv {
						if line := strings.Join(argv, " "); !strings.Contains(body, `"`+line) {
							t.Fatalf("named test %s does not assert the docker line %q", c.SiteProof, line)
						}
					}
					return
				}
				t.Fatalf("SiteProof names test %s, which this package does not have", c.SiteProof)
			}
			drive, ok := siteDrivers[c.Site+"/"+c.Name]
			if !ok {
				drive, ok = siteDrivers[c.Site]
			}
			if !ok {
				t.Fatalf("SiteProof is driven but no driver calls the method holding %s", c.Site)
			}
			applied := drive(t, c)
			if len(applied) != 1 {
				t.Fatalf("the site passed %d Desireds to Apply, want 1: %+v", len(applied), applied)
			}
			r, state := dockerContract(t, c.World)
			_ = r.Apply(context.Background(), applied[0])
			if argv := readArgv(t, state); !reflect.DeepEqual(argv, c.DockerArgv) {
				t.Errorf("the site's Desired runs docker\n got %q\nwant %q", argv, c.DockerArgv)
			}
		})
	}
}
