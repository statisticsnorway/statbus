package k8s

import (
	"bytes"
	"context"
	"crypto/tls"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	goruntime "runtime"
	"strings"
	"sync"
	"time"

	"github.com/statisticsnorway/statbus/cli/internal/dbdump"
	"github.com/statisticsnorway/statbus/cli/internal/dbroles"
	"github.com/statisticsnorway/statbus/cli/internal/maintenance"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"github.com/statisticsnorway/statbus/cli/internal/monitor"
	"github.com/statisticsnorway/statbus/cli/internal/registry"
	"github.com/statisticsnorway/statbus/cli/internal/supervisor"

	"github.com/statisticsnorway/statbus/cli/internal/upgrade"
)

// GitRuntime is the Kubernetes implementation of upgrade.Runtime (ticket
// c1b7dx step 3): every change to what runs is a commit to the site
// repository, which the GitOps tool applies; what runs is read from the
// cluster's workloads, never from Git alone. It drives the same site
// configuration Upgrade holds (repository, GitOps tool, maintenance page,
// data volume).
type GitRuntime struct {
	*Upgrade
	// ImageExists reports whether an image is published; nil means the
	// registry check (ImageExists).
	ImageExists func(ref string) (bool, error)
	// ImageConfigDigest resolves an image reference to its image ID for
	// the nodes' architecture; nil means the registry (ImageConfigDigest).
	ImageConfigDigest func(ref string) (string, error)
	// ImageDigest resolves an image reference to the digest a pod pulls
	// it by; nil means the registry (registry.ImageDigest).
	ImageDigest func(ref string) (string, error)
	// Dial opens a TCP connection to a Service address (host:port); nil
	// means net.DialTimeout with a one-second bound.
	Dial func(address string) error

	digestMu      sync.Mutex
	configDigests map[string]string // by repository@sha256 digest: immutable

	reasonMu         sync.Mutex
	lastImagesReason map[string]string
}

var _ upgrade.Runtime = (*GitRuntime)(nil)

func (g *GitRuntime) imageExists(ref string) (bool, error) {
	if g.ImageExists != nil {
		return g.ImageExists(ref)
	}
	return registry.ImageExists(ref)
}

// ImagesPublished reports whether every image of version tag is in the
// site's registry (g.Images), the check Handover repeats before it commits.
// A registry error counts as not published; discovery asks again next cycle.
func (g *GitRuntime) ImagesPublished(_ context.Context, tag string) bool {
	if err := g.ensureClone(); err != nil {
		g.imagesReason(tag, fmt.Sprintf("clone site repository: %v", err))
		return false
	}
	for _, ref := range g.Images(tag) {
		ok, err := g.imageExists(ref)
		if err != nil {
			g.imagesReason(tag, fmt.Sprintf("%s: %v", ref, err))
			return false
		}
		if !ok {
			g.imagesReason(tag, ref+" is not published")
			return false
		}
	}
	return true
}

// imagesReason logs why the images of tag are not published, once per
// distinct reason, so the repeated discovery check stays quiet until the
// reason changes.
func (g *GitRuntime) imagesReason(tag, reason string) {
	g.reasonMu.Lock()
	defer g.reasonMu.Unlock()
	if g.lastImagesReason[tag] == reason {
		return
	}
	if g.lastImagesReason == nil {
		g.lastImagesReason = map[string]string{}
	}
	g.lastImagesReason[tag] = reason
	g.logf("Images of %s not ready: %s", tag, reason)
}

// QuiesceClients switches off the clients (worker, app, rest) that run,
// in one commit, and waits until no pod of them is left.
func (g *GitRuntime) QuiesceClients(ctx context.Context) ([]string, error) {
	running, err := g.Observe(ctx, upgrade.ObserveQuery{})
	if err != nil {
		return nil, err
	}
	var stop []string
	for _, svc := range []string{"worker", "app", "rest"} {
		for _, s := range running {
			if s.Service == svc {
				stop = append(stop, svc)
				break
			}
		}
	}
	if len(stop) == 0 {
		return nil, nil
	}
	if err := g.Apply(ctx, upgrade.Desired{Stop: stop}); err != nil {
		return nil, err
	}
	return stop, nil
}

// DumpsDir is the server's, the checkout's dbdumps/ (dbdump.DumpsDir),
// where the chart mounts volume db-backups.
func (g *GitRuntime) DumpsDir() string { return dbdump.DumpsDir(g.ProjDir) }

// DumpDatabase runs pg_dump in this pod (the db image carries it) against
// the db Service, with the connection sb uses for migrations
// (migrate.PgDumpCommand, DOCKER_PSQL=0), into DumpsDir.
func (g *GitRuntime) DumpDatabase(context.Context) (string, error) {
	return dbdump.DumpDatabaseWith(g.ProjDir, g.DumpsDir(), func(dbName string) (*exec.Cmd, error) {
		_, prefix, env, err := migrate.PgDumpCommand(g.ProjDir)
		if err != nil {
			return nil, fmt.Errorf("construct pg_dump command: %w", err)
		}
		if len(prefix) > 0 {
			return nil, fmt.Errorf("construct pg_dump command: the upgrader pod runs pg_dump itself; set DOCKER_PSQL=0")
		}
		c := exec.Command("pg_dump", "-Fc", "--no-owner", "--exclude-table-data=auth.secrets", "-U", "postgres", dbName)
		c.Dir = g.ProjDir
		c.Env = env
		return c, nil
	})
}

// ImageReferenceID is the image ID (config digest) reference names now for
// the nodes' architecture, the identity Observe reports for a pod.
func (g *GitRuntime) ImageReferenceID(_ context.Context, reference string) (string, error) {
	id, err := g.resolveConfigDigest(reference)
	if err != nil {
		return "", fmt.Errorf("resolve %s in the registry: %w", reference, err)
	}
	return id, nil
}

// configDigest resolves a repository@sha256 reference once: a digest names
// the same content forever.
func (g *GitRuntime) configDigest(ref string) (string, error) {
	g.digestMu.Lock()
	id, ok := g.configDigests[ref]
	g.digestMu.Unlock()
	if ok {
		return id, nil
	}
	id, err := g.resolveConfigDigest(ref)
	if err != nil {
		return "", err
	}
	g.digestMu.Lock()
	if g.configDigests == nil {
		g.configDigests = map[string]string{}
	}
	g.configDigests[ref] = id
	g.digestMu.Unlock()
	return id, nil
}

func (g *GitRuntime) resolveConfigDigest(ref string) (string, error) {
	if g.ImageConfigDigest != nil {
		return g.ImageConfigDigest(ref)
	}
	return registry.ImageConfigDigest(ref, goruntime.GOARCH)
}

// SnapshotData copies pgdata/ (the data volume mounted in this pod) into
// dest with rsync, the database stopped, and leaves the copy owned by the
// pod's user, u=rwX,go=rX, as the server's helper container leaves it
// owned by the deploy user (upgrade exec.go rsyncShell): the upgrader then
// writes its operator-configuration snapshot into it and prunes it.
// pgdata/ belongs to postgres (uid 999) and the pod runs as statbus (uid
// 1000), so rsync reads and chowns with --super: the statbus-upgrader image
// gives its rsync the file capabilities chown, dac_override and fowner
// (cli/Dockerfile.upgrader), the pod's counterpart of the server's root
// helper container. It returns rsync's output with --stats.
func (g *GitRuntime) SnapshotData(out io.Writer, dest, _ string) (string, error) {
	owner := fmt.Sprintf("--chown=%d:%d", os.Getuid(), os.Getgid())
	return runRsync(out, 10*time.Minute, "-a", "--super", owner, "--chmod=u=rwX,go=rX", "--delete", "--stats", g.PGDataDir()+"/", dest+"/")
}

// RestoreData makes pgdata/ equal to source with rsync, leaving out the
// operator configuration snapshot (--super, as SnapshotData). The restored
// files keep the snapshot's owner by number, as the server's restore
// does; the db container, started as root, hands pgdata/ to postgres
// (docker-entrypoint.sh) before PostgreSQL starts.
func (g *GitRuntime) RestoreData(out io.Writer, source string) error {
	_, err := runRsync(out, upgrade.RestoreDBTimeout, "-a", "--super", "--numeric-ids", "--delete", "--exclude=/"+upgrade.OperatorConfigSnapshotDir+"/", source+"/", g.PGDataDir()+"/")
	return err
}

// runRsync bounds the copy as the server's helper container is bounded
// (snapshot 10 minutes, restore RestoreDBTimeout).
func runRsync(out io.Writer, timeout time.Duration, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	var buf bytes.Buffer
	cmd := exec.CommandContext(ctx, "rsync", args...)
	cmd.Stdout = io.MultiWriter(out, &buf)
	cmd.Stderr = io.MultiWriter(out, &buf)
	if err := cmd.Run(); err != nil {
		return buf.String(), fmt.Errorf("rsync %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(buf.String()))
	}
	return buf.String(), nil
}

// InspectServicesCommand lists the site's workloads and pods, scaled-down
// ones included.
func (g *GitRuntime) InspectServicesCommand() string {
	return "kubectl -n " + g.Namespace + " get deployments,statefulsets,pods"
}

// InstallCommand is ./sb install in the upgrader pod's checkout, which runs
// the same crash recovery as on a server against the pod's runtime.
func (g *GitRuntime) InstallCommand() string {
	return "kubectl -n " + g.Namespace + " exec deploy/statbus-upgrader -- sh -c 'cd ~/statbus && ./sb install'"
}

// PostgRESTHealthURL is auth_status on the rest Service, the address the
// site's own clients use inside the cluster.
func (g *GitRuntime) PostgRESTHealthURL() (string, error) {
	port, err := g.servicePort("rest")
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("http://rest.%s.svc:%d/rpc/auth_status", g.Namespace, port), nil
}

// PostgRESTReadyTarget is the rest pod's readiness: the chart's readiness
// probe GETs PostgREST's admin /ready inside the pod. The admin server has
// no Service, so the upgrader reads the probe's verdict rather than the
// admin port.
func (g *GitRuntime) PostgRESTReadyTarget() (string, error) {
	return "the rest pod's readiness (its probe GETs admin /ready) and the rest Service", nil
}

// ProbePostgRESTReady is 200 when rest is healthy as Observe reads it (pod
// ready, a ready endpoint of the rest Service, the Service accepting a
// connection) and 503 when its pod runs but is not yet healthy.
func (g *GitRuntime) ProbePostgRESTReady(*http.Client) (int, error) {
	states, err := g.Observe(context.Background(), upgrade.ObserveQuery{HealthOf: "rest"})
	if len(states) > 0 && states[0].Healthy {
		return http.StatusOK, nil
	}
	if len(states) > 0 && states[0].State == "running" {
		return http.StatusServiceUnavailable, nil
	}
	if err == nil {
		err = fmt.Errorf("rest has no running pod")
	}
	return 0, err
}

// dbPod is the database's pod: the db StatefulSet's one replica, the name
// the upgrader's Role grants pods/exec on (helm/statbus upgrader-rbac.yaml).
const dbPod = "db-0"

// AdminPsql is psql in the db pod's db container through the API's exec,
// as `docker compose exec db` is on a server: the container's local socket,
// SQL on stdin.
func (g *GitRuntime) AdminPsql() dbroles.Runner {
	return func(ctx context.Context, t dbroles.Target, stdin string) (string, error) {
		out, err := g.Kube.Exec(ctx, g.Namespace, dbPod, "db", dbroles.PsqlCommand(t), stdin)
		if err != nil {
			return "", fmt.Errorf("psql in the db container: %w", err)
		}
		return out, nil
	}
}

// RenderedServingImages is the image each serving service runs from the
// checkout's configuration, as Docker Compose renders it from the
// checkout's .env: the image of the service's workload (what the GitOps
// tool applied from the site repository, whether or not the service runs)
// at the checkout's version (.env COMMIT_SHORT), which is what a recreating
// start commits to the site repository (Apply). The chart tags StatBus's
// images with the version; an image tagged otherwise (an upstream one) is
// what the workload names. A rollback restores the checkout before it
// starts the source again, so the workloads may still name the target.
func (g *GitRuntime) RenderedServingImages(context.Context) (map[string]string, error) {
	version, err := EnvCommitShort(g.ProjDir)
	if err != nil {
		return nil, err
	}
	images := map[string]string{}
	for _, svc := range []string{"app", "worker", "rest", "proxy"} {
		_, image, err := g.templateImage(svc)
		if err != nil {
			return nil, err
		}
		if i := strings.LastIndex(image, ":"); i > strings.LastIndex(image, "/") && commitShortTag.MatchString(image[i+1:]) {
			image = image[:i+1] + version
		}
		images[svc] = image
	}
	return images, nil
}

// commitShortTag is the tag the chart gives StatBus's images: the version's
// commit_short.
var commitShortTag = regexp.MustCompile(`^[0-9a-f]{8}$`)

// templateImage reads the image a service's workload starts its pods from:
// the StatefulSet db, the Deployment of every other service. It returns the
// workload's name as kind/name.
func (g *GitRuntime) templateImage(svc string) (workload, image string, err error) {
	kind := "deployments"
	if svc == "db" {
		kind = "statefulsets"
	}
	var d struct {
		Spec struct {
			Template struct {
				Spec struct {
					Containers []struct {
						Image string `json:"image"`
					} `json:"containers"`
				} `json:"spec"`
			} `json:"template"`
		} `json:"spec"`
	}
	if err := g.Kube.Get(fmt.Sprintf("/apis/apps/v1/namespaces/%s/%s/%s", g.Namespace, kind, svc), &d); err != nil {
		return "", "", fmt.Errorf("read the %s workload: %v", svc, err)
	}
	if len(d.Spec.Template.Spec.Containers) == 0 || d.Spec.Template.Spec.Containers[0].Image == "" {
		return "", "", fmt.Errorf("the %s workload names no image", svc)
	}
	return strings.TrimSuffix(kind, "s") + "/" + svc, d.Spec.Template.Spec.Containers[0].Image, nil
}

// stoppedState is a stopped service as Docker reports a stopped container:
// what starting it runs. A workload at zero replicas has no pod, so its
// identity is its pod template: ID the workload, image the template's
// reference, image ID that reference's config digest (resolved each time,
// as a tag may be moved).
func (g *GitRuntime) stoppedState(svc string) (upgrade.ServiceState, error) {
	workload, image, err := g.templateImage(svc)
	if err != nil {
		return upgrade.ServiceState{}, err
	}
	imageID, resolveErr := g.resolveConfigDigest(image)
	s := upgrade.ServiceState{ID: workload, Service: svc, State: "exited", Image: image, ImageID: imageID}
	s.RequestedImage = func(context.Context) (string, error) { return image, nil }
	s.DaemonImageID = func(context.Context) (string, error) {
		if resolveErr != nil {
			return "", fmt.Errorf("%s template image identity: %v", workload, resolveErr)
		}
		return imageID, nil
	}
	return s, nil
}

// ensureClone clones the site repository once; commit fetches before each
// change.
func (g *GitRuntime) ensureClone() error {
	if _, err := os.Stat(filepath.Join(g.RepoDir, ".git")); err == nil {
		return nil
	}
	return g.clone()
}

// SetMaintenance writes or removes the maintenance marker in the
// maintenance folder (maintenance.MarkerPath, the maintenance volume the
// proxy mounts read-only at /statbus-maintenance), as a server's upgrader
// does, and waits until the site answers accordingly (5amxt1).
func (g *GitRuntime) SetMaintenance(on bool, note string) error {
	state := map[bool]string{true: "on", false: "off"}[on]
	start := time.Now()
	marker := maintenance.MarkerPath(g.ProjDir)
	if on {
		if note == "" {
			note = "upgrade in progress\n"
		}
		if err := os.MkdirAll(filepath.Dir(marker), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(marker, []byte(note), 0o644); err != nil {
			return fmt.Errorf("write the maintenance marker: %w", err)
		}
	} else if err := os.Remove(marker); err != nil && !os.IsNotExist(err) {
		return fmt.Errorf("remove the maintenance marker: %w", err)
	}
	if err := g.waitSite(on); err != nil {
		return err
	}
	g.logf("Applied: maintenance %s (%s)", state, time.Since(start).Round(time.Second))
	return nil
}

// waitSite waits until the site, asked through the proxy Service, answers
// 503 (the maintenance page) when want503, and otherwise anything else.
func (g *GitRuntime) waitSite(want503 bool) error {
	if g.SiteURL == "" || g.ProxyAddr == "" {
		return nil
	}
	host := strings.TrimPrefix(strings.TrimPrefix(g.SiteURL, "https://"), "http://")
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		TLSClientConfig: &tls.Config{ServerName: host, InsecureSkipVerify: true},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, g.ProxyAddr)
		},
	}}
	deadline := time.Now().Add(3 * time.Minute)
	for {
		resp, err := client.Get("https://" + host + "/")
		if err == nil {
			_ = resp.Body.Close()
			if (resp.StatusCode == http.StatusServiceUnavailable) == want503 {
				return nil
			}
		}
		if time.Now().After(deadline) {
			last := fmt.Sprint(err)
			if err == nil {
				last = resp.Status
			}
			return fmt.Errorf("site did not switch maintenance=%v within 3m (last answer: %s)", want503, last)
		}
		time.Sleep(3 * time.Second)
	}
}

// StorageRoot is the db's data volume as mounted in this pod; images live
// on the nodes, which the cluster manages.
func (g *GitRuntime) StorageRoot(context.Context) (string, error) {
	return g.DataDir, nil
}

// DataPaths are the data volume's pgdata/ and the snapshot volume, both
// mounted into the upgrader pod.
func (g *GitRuntime) DataPaths() (pgdata, snapshots string) {
	return g.PGDataDir(), g.snapshotRoot()
}

// Apply commits the running switches of desired and waits on the cluster
// until the workloads show them: Stop off (no pod left), the images
// published when Pull is set, then Start on at the repository's version
// and ready, within Timeout plus the HealthyWithin the caller gives the
// started services to become healthy. Recreate needs nothing more: the
// GitOps tool applies the repository's version.
func (g *GitRuntime) Apply(ctx context.Context, d upgrade.Desired) error {
	if err := g.ensureClone(); err != nil {
		return upgrade.ApplyFailed(upgrade.ApplyStageStop, fmt.Errorf("clone site repository: %w", err), "")
	}
	timeout := d.Timeout
	if timeout == 0 {
		timeout = g.Timeout
	}
	if len(d.Stop) > 0 {
		what := "switch " + strings.Join(d.Stop, " ") + " off"
		if _, err := g.commit("upgrade: "+what, func() error { return g.setRunning(d.Stop, false) }); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageStop, fmt.Errorf("%s: %w", what, err), "")
		}
		if err := g.await(ctx, what, d.Stop, false, timeout); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageVerify, err, "")
		}
	}
	if d.Pull {
		version, err := EnvCommitShort(g.ProjDir)
		if err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStagePull, err, "")
		}
		for _, ref := range g.Images(version) {
			ok, err := g.imageExists(ref)
			if err != nil {
				return upgrade.ApplyFailed(upgrade.ApplyStagePull, err, "")
			}
			if !ok {
				return upgrade.ApplyFailed(upgrade.ApplyStagePull, fmt.Errorf("image %s does not exist", ref), "")
			}
		}
	}
	if len(d.Start) > 0 {
		what := "switch " + strings.Join(d.Start, " ") + " on"
		change := func() error { return g.setRunning(d.Start, true) }
		if d.Recreate {
			// As Docker Compose recreates from the checkout (the image tag
			// in .env, the services in its compose files), the site
			// repository takes the checkout's version and chart in the same
			// commit that switches the services on.
			version, err := EnvCommitShort(g.ProjDir)
			if err != nil {
				return upgrade.ApplyFailed(upgrade.ApplyStageStart, err, "")
			}
			what += " at " + version
			// As Docker Compose recreates a container with the environment
			// .env gives it now, each started service's Secret takes the
			// checkout's settings first, and so do the site's own files
			// (SiteFiles): the checkout is the site's one home of its
			// settings (skjn5m). The commit records the Secret's version, so
			// a pod whose settings changed is replaced even at the same
			// image, and seals every object whose version the repository
			// has not recorded (sealedKey).
			settings, written, versions, err := g.writeSettings(ctx, d.Start)
			if err != nil {
				return upgrade.ApplyFailed(upgrade.ApplyStageStart, err, "")
			}
			change = func() error {
				if err := RecreateAt(g.RepoDir, version, d.Start); err != nil {
					return err
				}
				if err := VendorChart(g.ProjDir, g.RepoDir); err != nil {
					return err
				}
				var changed []Object
				for _, o := range written {
					recorded, err := Value(g.RepoDir, sealedKey(o))
					if err != nil {
						return err
					}
					if recorded != versions[objectName(o)] {
						changed = append(changed, o)
					}
				}
				if err := Reseal(g.RepoDir, changed); err != nil {
					return fmt.Errorf("seal the changed settings into the site repository: %w", err)
				}
				for _, o := range changed {
					if err := SetValue(g.RepoDir, sealedKey(o), versions[objectName(o)]); err != nil {
						return err
					}
				}
				for _, svc := range d.Start {
					if err := SetValue(g.RepoDir, settingsKey(svc), settings[svc]); err != nil {
						return err
					}
				}
				return g.setRunning(d.Start, true)
			}
		}
		if _, err := g.commit("upgrade: "+what, change); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageStart, fmt.Errorf("%s: %w", what, err), "")
		}
		if err := g.await(ctx, what, d.Start, true, timeout+d.HealthyWithin); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageStart, err, "")
		}
	}
	return nil
}

// settingsKey is the values-site.yaml key holding the resourceVersion of
// svc's Secret statbus-env-<svc>; the chart puts it on the service's pods
// (statbus.settingsAnnotation), so new settings replace them.
func settingsKey(svc string) string { return svc + "Settings" }

// sealedKey is the values-site.yaml key holding the resourceVersion of the
// cluster's object o that the repository's sealed copy holds: statbus-env-app
// is envAppSealed. An object is resealed when the cluster's version differs
// from it, so a version written to the cluster by an attempt whose commit
// never landed is sealed by the next attempt.
func sealedKey(o Object) string {
	parts := strings.Split(strings.TrimPrefix(objectName(o), "statbus-"), "-")
	for i := 1; i < len(parts); i++ {
		if parts[i] != "" {
			parts[i] = strings.ToUpper(parts[i][:1]) + parts[i][1:]
		}
	}
	return strings.Join(parts, "") + "Sealed"
}

// writeSettings writes each started service's Secret statbus-env-<svc>
// with the environment the checkout's .env gives it (ServiceSecrets), and
// the site's own files (SiteFiles), and returns each service's settings
// version, the objects written and each one's resourceVersion by name. A service's settings
// version is its Secret's resourceVersion, unchanged when the settings
// are; the proxy's also carries those of the Caddy config and the custom
// certificates it mounts, so a new Caddyfile replaces its pod as Compose
// recreates the proxy with it.
func (g *GitRuntime) writeSettings(ctx context.Context, services []string) (map[string]string, []Object, map[string]string, error) {
	envs, err := ServiceSecrets(ctx, g.ProjDir, g.Namespace, services)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("render the services' settings from %s: %w", g.ProjDir, err)
	}
	site, err := SiteFiles(g.ProjDir, g.Namespace)
	if err != nil {
		return nil, nil, nil, fmt.Errorf("read the site's files from %s: %w", g.ProjDir, err)
	}
	versions := map[string]string{}
	written := append(envs, site...)
	for _, o := range written {
		rv, err := g.writeObject(o)
		if err != nil {
			return nil, nil, nil, err
		}
		versions[objectName(o)] = rv
	}
	out := map[string]string{}
	for _, svc := range services {
		out[svc] = versions["statbus-env-"+svc]
	}
	if _, ok := out["proxy"]; ok {
		out["proxy"] += "." + versions["statbus-caddy-config"] + "." + versions["statbus-custom-certs"]
	}
	return out, written, versions, nil
}

func objectName(o Object) string {
	return o.Manifest["metadata"].(map[string]any)["name"].(string)
}

// writeObject replaces the Secret or ConfigMap o in the cluster and
// returns its resourceVersion (the API server keeps the resourceVersion of
// an update that changes nothing).
func (g *GitRuntime) writeObject(o Object) (string, error) {
	kind := "configmaps"
	if o.Secret {
		kind = "secrets"
	}
	name := objectName(o)
	path := fmt.Sprintf("/api/v1/namespaces/%s/%s/%s", g.Namespace, kind, name)
	var after struct {
		Metadata struct {
			ResourceVersion string `json:"resourceVersion"`
		} `json:"metadata"`
	}
	if err := g.Kube.Do("PUT", path, "application/json", o.Manifest, &after); err != nil {
		return "", fmt.Errorf("write %s %s from the checkout: %w", kind, name, err)
	}
	return after.Metadata.ResourceVersion, nil
}

// await waits until every service's workload is on (ready at the
// repository's version) or off (no pod left), reacting to each change of
// the first unsettled workload through a Kubernetes watch, and asking the
// GitOps tool to read the repository again while it waits.
func (g *GitRuntime) await(parent context.Context, what string, services []string, on bool, timeout time.Duration) error {
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	done := g.waitRunning(services, on)
	last := ""
	unstuck := false
	for n := 0; ; n++ {
		ok, state, err := done()
		if err == nil && ok {
			g.logf("Applied: %s", what)
			return nil
		}
		if state != last {
			g.logf("Waiting: %s: %s", what, state)
			last = state
		}
		if n%2 == 1 {
			g.refresh()
			if !unstuck {
				unstuck = g.unstick()
			}
		}
		if ctx.Err() != nil {
			// The caller's context ended (the process is stopping) before the
			// timeout: say so and wrap its error, so a caller can tell a stop from
			// a workload that never settled.
			if parent.Err() != nil {
				return fmt.Errorf("%s: stopped while waiting (last: %s %v): %w", what, state, err, parent.Err())
			}
			return fmt.Errorf("%s: not applied within %s (last: %s %v): %w", what, timeout, state, err, ctx.Err())
		}
		svc := pendingService(state, services)
		if werr := g.Kube.AwaitChange(ctx, workloadPath(g.Namespace, svc)); werr != nil && ctx.Err() == nil {
			g.logf("Watch %s: %v (checking again)", svc, werr)
			time.Sleep(2 * time.Second)
		}
	}
}

// pendingService names the service a wait state is about ("<svc>: ..."),
// else the first service.
func pendingService(state string, services []string) string {
	for _, s := range services {
		if strings.HasPrefix(state, s+":") {
			return s
		}
	}
	return services[0]
}

type podList struct {
	Items []pod `json:"items"`
}

type pod struct {
	Metadata struct {
		Name              string     `json:"name"`
		DeletionTimestamp *time.Time `json:"deletionTimestamp"`
	} `json:"metadata"`
	Spec struct {
		Containers []struct {
			Image string `json:"image"`
		} `json:"containers"`
	} `json:"spec"`
	Status struct {
		Phase             string `json:"phase"`
		ContainerStatuses []struct {
			Ready        bool   `json:"ready"`
			RestartCount int    `json:"restartCount"`
			ImageID      string `json:"imageID"`
			State        struct {
				Running *struct {
					StartedAt time.Time `json:"startedAt"`
				} `json:"running"`
			} `json:"state"`
			LastState struct {
				Terminated *struct {
					Reason    string    `json:"reason"`
					ExitCode  int       `json:"exitCode"`
					StartedAt time.Time `json:"startedAt"`
				} `json:"terminated"`
			} `json:"lastState"`
		} `json:"containerStatuses"`
	} `json:"status"`
}

// pods lists the pods of a service's workload (label app.kubernetes.io/component
// as the chart sets it).
func (g *GitRuntime) pods(service string) ([]pod, error) {
	var l podList
	sel := url.QueryEscape("app.kubernetes.io/component=" + service)
	err := g.Kube.Get(fmt.Sprintf("/api/v1/namespaces/%s/pods?labelSelector=%s", g.Namespace, sel), &l)
	return l.Items, err
}

// Observe reads the workloads' pods: one ServiceState per pod (a stopped
// service, with no pod, only with q.Stopped). Health is the pod's
// readiness, which the chart's probes decide. RequestedImage is the pod's
// image reference, DaemonImageID the image the kubelet resolved.
func (g *GitRuntime) Observe(_ context.Context, q upgrade.ObserveQuery) ([]upgrade.ServiceState, error) {
	services := Services
	if q.HealthOf != "" {
		services = []string{q.HealthOf}
	}
	var states []upgrade.ServiceState
	for _, svc := range services {
		pods, err := g.pods(svc)
		if err != nil {
			return nil, upgrade.ObserveFailed(upgrade.ObserveStageRun, err, "")
		}
		if len(pods) == 0 {
			switch {
			case q.HealthOf != "":
				states = append(states, upgrade.ServiceState{Service: svc, State: "exited"})
			case q.Stopped:
				st, err := g.stoppedState(svc)
				if err != nil {
					return nil, upgrade.ObserveFailed(upgrade.ObserveStageRun, err, "")
				}
				states = append(states, st)
			}
			continue
		}
		for _, p := range pods {
			states = append(states, podState(svc, p, g.configDigest))
		}
	}
	if q.HealthOf != "" && len(states) > 0 && states[0].Healthy {
		published, err := g.publishedOnService(q.HealthOf, states[0].ID)
		if err != nil {
			return states, upgrade.ObserveFailed(upgrade.ObserveStageRun, err, "")
		}
		if published {
			published, err = g.answersOnService(q.HealthOf)
			if err != nil {
				return states, upgrade.ObserveFailed(upgrade.ObserveStageRun, err, "")
			}
		}
		states[0].Healthy = published
	}
	if q.HealthOf != "" && (len(states) == 0 || !states[0].Healthy) {
		return states, upgrade.ObserveFailed(upgrade.ObserveStageRun, fmt.Errorf("%s is not ready", q.HealthOf), "")
	}
	return states, nil
}

// publishedOnService reports whether the service's EndpointSlices list the
// pod as a ready endpoint. A service is healthy when it answers on the route
// its clients dial, its Service: a pod becomes Ready before kube-proxy
// routes to it, and a terminating pod stays Ready after it has left the
// endpoints, so container readiness alone is not reachability.
func (g *GitRuntime) publishedOnService(service, podName string) (bool, error) {
	var l struct {
		Items []struct {
			Endpoints []struct {
				Conditions struct {
					Ready *bool `json:"ready"`
				} `json:"conditions"`
				TargetRef *struct {
					Kind string `json:"kind"`
					Name string `json:"name"`
				} `json:"targetRef"`
			} `json:"endpoints"`
		} `json:"items"`
	}
	sel := url.QueryEscape("kubernetes.io/service-name=" + service)
	if err := g.Kube.Get(fmt.Sprintf("/apis/discovery.k8s.io/v1/namespaces/%s/endpointslices?labelSelector=%s", g.Namespace, sel), &l); err != nil {
		return false, fmt.Errorf("read %s endpoints: %w", service, err)
	}
	for _, slice := range l.Items {
		for _, e := range slice.Endpoints {
			if e.TargetRef != nil && e.TargetRef.Kind == "Pod" && e.TargetRef.Name == podName && e.Conditions.Ready != nil && *e.Conditions.Ready {
				return true, nil
			}
		}
	}
	return false, nil
}

// servicePort is the first port of the service's Service.
func (g *GitRuntime) servicePort(service string) (int, error) {
	var svc struct {
		Spec struct {
			Ports []struct {
				Port int `json:"port"`
			} `json:"ports"`
		} `json:"spec"`
	}
	if err := g.Kube.Get(fmt.Sprintf("/api/v1/namespaces/%s/services/%s", g.Namespace, service), &svc); err != nil {
		return 0, fmt.Errorf("read Service %s: %w", service, err)
	}
	if len(svc.Spec.Ports) == 0 {
		return 0, fmt.Errorf("the Service %s has no port", service)
	}
	return svc.Spec.Ports[0].Port, nil
}

// answersOnService reports whether the service's Service accepts a TCP
// connection on its first port, the address its clients dial. kube-proxy
// programs the route a moment after the EndpointSlice marks the pod ready,
// and until then the Service refuses connections.
func (g *GitRuntime) answersOnService(service string) (bool, error) {
	port, err := g.servicePort(service)
	if err != nil {
		return false, err
	}
	address := fmt.Sprintf("%s.%s.svc:%d", service, g.Namespace, port)
	dial := g.Dial
	if dial == nil {
		dial = func(address string) error {
			c, err := net.DialTimeout("tcp", address, time.Second)
			if err == nil {
				_ = c.Close()
			}
			return err
		}
	}
	return dial(address) == nil, nil
}

// immutableImageID is the digest of a container status's imageID in the
// form the upgrader records an image's identity: sha256:<hex>. The kubelet
// reports it as <repository>@sha256:<hex> (docker.io/..., ghcr.io/..., a
// registry host:port/...), sometimes with a docker-pullable:// prefix, or
// as the bare digest.
func immutableImageID(raw string) string {
	if i := strings.LastIndex(raw, "@"); i >= 0 {
		return raw[i+1:]
	}
	return strings.TrimPrefix(raw, "docker-pullable://")
}

// podState reads a pod as a ServiceState. ImageID is the image's content
// identity (its config digest, as Docker's image ID): the kubelet's imageID
// names the image by any one of the repository digests the node stored it
// under, so resolve turns that digest into the config digest. When it cannot
// (registry unreachable), ImageID stays empty and DaemonImageID reports why.
func podState(svc string, p pod, resolve func(ref string) (string, error)) upgrade.ServiceState {
	s := upgrade.ServiceState{ID: p.Metadata.Name, Service: svc, State: strings.ToLower(p.Status.Phase)}
	image := ""
	if len(p.Spec.Containers) > 0 {
		image = p.Spec.Containers[0].Image
	}
	var imageID string
	var resolveErr error
	if len(p.Status.ContainerStatuses) > 0 {
		cs := p.Status.ContainerStatuses[0]
		s.Healthy = cs.Ready && p.Metadata.DeletionTimestamp == nil
		if cs.State.Running != nil {
			s.State = "running"
		}
		if digest := immutableImageID(cs.ImageID); digest != "" {
			imageID, resolveErr = resolve(registry.Repository(image) + "@" + digest)
		}
	}
	s.Image, s.ImageID = image, imageID
	s.RequestedImage = func(context.Context) (string, error) { return image, nil }
	s.DaemonImageID = func(context.Context) (string, error) {
		if resolveErr != nil {
			return "", fmt.Errorf("pod %s image identity: %v", p.Metadata.Name, resolveErr)
		}
		if imageID == "" {
			return "", fmt.Errorf("pod %s reports no image ID yet", p.Metadata.Name)
		}
		return imageID, nil
	}
	return s
}

// ServiceSections is the bundle's view of the services in the cluster: each
// service's pods (phase, readiness, restarts, image), as `kubectl get pods`
// lists them, each service's last 200 lines (Logs), and the upgrader's
// journal.
func (g *GitRuntime) ServiceSections(ctx context.Context) []upgrade.BundleSection {
	var b strings.Builder
	for _, svc := range Services {
		pods, err := g.pods(svc)
		if err != nil {
			fmt.Fprintf(&b, "%s: (could not list pods: %v)\n", svc, err)
			continue
		}
		if len(pods) == 0 {
			fmt.Fprintf(&b, "%s: no pod\n", svc)
		}
		for _, p := range pods {
			ready, restarts := 0, 0
			for _, c := range p.Status.ContainerStatuses {
				if c.Ready {
					ready++
				}
				restarts += c.RestartCount
			}
			image := ""
			if len(p.Spec.Containers) > 0 {
				image = p.Spec.Containers[0].Image
			}
			fmt.Fprintf(&b, "%s: %s %s ready %d/%d restarts %d %s\n", svc, p.Metadata.Name, p.Status.Phase,
				ready, len(p.Status.ContainerStatuses), restarts, image)
		}
	}
	sections := []upgrade.BundleSection{{Title: "kubectl -n " + g.Namespace + " get pods", Body: b.String()}}
	for _, svc := range Services {
		body, err := g.Logs(ctx, svc, 200)
		if err != nil {
			body += fmt.Sprintf("\n(could not read the logs: %v)\n", err)
		}
		sections = append(sections, upgrade.BundleSection{Title: fmt.Sprintf("kubectl -n %s logs %s (tail 200)", g.Namespace, svc), Body: body})
	}
	return append(sections, upgrade.BundleSection{Title: upgrade.UpgraderJournalTitle, Body: upgraderJournal()})
}

// upgraderJournal is the last 200 lines of the upgrader units in the
// supervisor's journal (supervisor.JournalPath, on the home volume), as
// journalctl -u 'statbus-upgrader@*' shows them on a server.
func upgraderJournal() string {
	recs, err := supervisor.ReadJournal(supervisor.JournalPath(), []string{"statbus-upgrader@*", "statbus-upgrade@*"})
	if err != nil {
		return fmt.Sprintf("(journal unavailable: %v)", err)
	}
	if len(recs) > 200 {
		recs = recs[len(recs)-200:]
	}
	var b strings.Builder
	for _, r := range recs {
		b.WriteString(supervisor.Short(r) + "\n")
	}
	return upgrade.RedactInlineSecrets(b.String())
}

// SettleUpgrader moves the upgrader pod to the statbus-upgrader image of
// the version the checkout runs, by digest (upgraderDigest), as the
// upgrade's last action. A changed digest is one commit, which replaces
// this pod once the GitOps tool applies it, so nothing waits for it; an
// unchanged one is no commit and the pod stays.
func (g *GitRuntime) SettleUpgrader(context.Context) error {
	if err := g.ensureClone(); err != nil {
		return fmt.Errorf("clone site repository: %w", err)
	}
	version, err := EnvCommitShort(g.ProjDir)
	if err != nil {
		return err
	}
	ref := UpgraderImage(g.Registry, version)
	resolve := registry.ImageDigest
	if g.ImageDigest != nil {
		resolve = g.ImageDigest
	}
	digest, err := resolve(ref)
	if err != nil {
		return fmt.Errorf("the statbus-upgrader image of %s: %w", version, err)
	}
	rev, err := g.commit("upgrade: statbus-upgrader at "+version, func() error {
		return SetUpgraderDigest(g.RepoDir, digest)
	})
	if err != nil {
		return fmt.Errorf("move the upgrader to %s: %w", ref, err)
	}
	if rev == "" {
		g.logf("The upgrader pod runs the statbus-upgrader image of %s already (%s); it stays.", version, digest)
		return nil
	}
	g.logf("Moved the upgrader pod to the statbus-upgrader image of %s (%s); it restarts when the site applies it.", version, digest)
	return nil
}

// Logs returns the last lines of the service's first pod.
func (g *GitRuntime) Logs(_ context.Context, service string, lines int) (string, error) {
	pods, err := g.pods(service)
	if err != nil {
		return "", err
	}
	if len(pods) == 0 {
		return "", fmt.Errorf("%s has no pod", service)
	}
	out, err := g.Kube.Raw(fmt.Sprintf("/api/v1/namespaces/%s/pods/%s/log?tailLines=%d", g.Namespace, pods[0].Metadata.Name, lines))
	return string(out), err
}

// KilledForMemory reads how the service's container last ended from its
// pod's lastState.terminated: reason OOMKilled, exit code, start time.
func (g *GitRuntime) KilledForMemory(_ context.Context, service string) (upgrade.ContainerExit, bool) {
	var st upgrade.ContainerExit
	pods, err := g.pods(service)
	if err != nil || len(pods) == 0 || len(pods[0].Status.ContainerStatuses) == 0 {
		return st, false
	}
	cs := pods[0].Status.ContainerStatuses[0]
	if cs.State.Running != nil {
		st.Running = true
	}
	if t := cs.LastState.Terminated; t != nil {
		st.OOMKilled = t.Reason == "OOMKilled"
		st.ExitCode = t.ExitCode
		st.StartedAt = t.StartedAt
	}
	return st, true
}

// ProcureSb writes ./sb of statbus-sb:<short> in the site's registry to
// sbPath for this pod's architecture, as a server takes it with docker
// create and docker cp (ExtractImageFile).
func (g *GitRuntime) ProcureSb(short, _ string, sbPath string) error {
	return registry.ExtractImageFile(fmt.Sprintf("%s/statbus-sb:%s", g.Registry, short), goruntime.GOARCH, "sb", sbPath)
}

// ReleaseFromRegistry: on Kubernetes a tagged release is its commit's
// images in the site's registry (upgrade.Runtime.ReleaseFromRegistry).
func (g *GitRuntime) ReleaseFromRegistry() bool { return true }

// Volumes are the upgrader pod's mounts of the StatBus volumes
// (helm/statbus/templates/upgrader.yaml), each with its own size, named as
// their claims (upgrade.Runtime.Volumes).
func (g *GitRuntime) Volumes() []monitor.Volume {
	return []monitor.Volume{
		{Name: "upgrader-home", Path: g.Home},
		{Name: "db-data", Path: g.DataDir},
		{Name: "db-snapshots", Path: g.snapshotRoot()},
		{Name: "db-backups", Path: g.DumpsDir()},
		{Name: "maintenance", Path: maintenance.Dir(g.ProjDir)},
	}
}

// ServingProbes measure the site the way the cluster serves it, under the
// server's check names and readings (upgrade.Runtime.ServingProbes, task
// qm20wj): services are the workloads' pods, each up when one is ready
// (the chart's probes decide), the database healthy when its pod is; the
// API is rest ready on its Service (ProbePostgRESTReady); the site is the
// site's name as Caddy serves it on the proxy's Service.
func (g *GitRuntime) ServingProbes() *monitor.ServingProbes {
	return &monitor.ServingProbes{
		Services: g.servicesProbe,
		API: func(context.Context) (bool, error) {
			code, _ := g.ProbePostgRESTReady(nil)
			return code == http.StatusOK, nil
		},
		Site: monitor.SiteProbeAt(g.ProjDir, fmt.Sprintf("proxy.%s.svc", g.Namespace)),
	}
}

func (g *GitRuntime) servicesProbe(context.Context) (monitor.ServiceResult, error) {
	result := monitor.ServiceResult{Total: len(Services)}
	for _, svc := range Services {
		pods, err := g.pods(svc)
		if err != nil {
			return monitor.ServiceResult{}, err
		}
		ready := false
		for _, p := range pods {
			if podState(svc, p, func(string) (string, error) { return "", nil }).Healthy {
				ready = true
			}
		}
		if ready {
			result.Running++
		} else {
			result.Down = append(result.Down, svc)
		}
		if svc == "db" {
			result.DBHealthy = ready
		}
	}
	return result, nil
}
