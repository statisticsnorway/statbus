package k8s

import (
	"bytes"
	"context"
	"fmt"
	"github.com/statisticsnorway/statbus/cli/internal/dbdump"
	"github.com/statisticsnorway/statbus/cli/internal/migrate"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	goruntime "runtime"
	"strings"
	"sync"
	"time"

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
	// HandoverDeadline bounds the wait for the rollout to replace this pod
	// after the handover commit; zero means Upgrade.Timeout.
	HandoverDeadline time.Duration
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
	return ImageExists(ref)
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

// DumpsDir is dbdumps/ on the snapshot volume, which outlives every pod
// (the upgrade snapshots there are pre-upgrade-* directories, so the two
// never meet).
func (g *GitRuntime) DumpsDir() string { return filepath.Join(g.snapshotRoot(), "dbdumps") }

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
	return ImageConfigDigest(ref, goruntime.GOARCH)
}

// SnapshotData copies pgdata/ (the data volume mounted in this pod) into
// dest with rsync, the database stopped; the pod runs as the files' owner,
// so no ownership hand-over follows. It returns rsync's output with --stats.
func (g *GitRuntime) SnapshotData(out io.Writer, dest, _ string) (string, error) {
	return runRsync(out, 10*time.Minute, "-a", "--delete", "--stats", g.PGDataDir()+"/", dest+"/")
}

// RestoreData makes pgdata/ equal to source with rsync, leaving out the
// operator configuration snapshot. statbus-tmp/ (the marker) sits beside
// pgdata/ and is not touched.
func (g *GitRuntime) RestoreData(out io.Writer, source string) error {
	_, err := runRsync(out, upgrade.RestoreDBTimeout, "-a", "--delete", "--exclude=/"+upgrade.OperatorConfigSnapshotDir+"/", source+"/", g.PGDataDir()+"/")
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

// InstallCommand is sb install in the upgrader pod, which runs the same
// crash recovery as on a server against the pod's runtime.
func (g *GitRuntime) InstallCommand() string {
	return "kubectl -n " + g.Namespace + " exec deploy/upgrader -- sb install"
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

// RenderedServingImages reads each serving service's image from its
// Deployment's pod template: what the GitOps tool applied from the site
// repository, whether or not the service runs (running: false only sets
// replicas to 0).
func (g *GitRuntime) RenderedServingImages(context.Context) (map[string]string, error) {
	images := map[string]string{}
	for _, svc := range []string{"app", "worker", "rest", "proxy"} {
		_, image, err := g.templateImage(svc)
		if err != nil {
			return nil, err
		}
		images[svc] = image
	}
	return images, nil
}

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

// SetMaintenance switches the maintenance page through its ConfigMap and
// waits until the site answers accordingly. The note stays on the page the
// chart renders; the ConfigMap only switches it.
func (g *GitRuntime) SetMaintenance(on bool, _ string) error {
	state := map[bool]string{true: "on", false: "off"}[on]
	// The kubelet applies a changed ConfigMap to the proxy within about a
	// minute; this line says what the wait is for.
	g.logf("Waiting: maintenance %s: the site answers accordingly once the kubelet applies the ConfigMap (up to about a minute)", state)
	start := time.Now()
	set := g.Maint.Off
	if on {
		set = g.Maint.On
	}
	if err := set(); err != nil {
		return err
	}
	g.logf("Applied: maintenance %s (%s)", state, time.Since(start).Round(time.Second))
	return nil
}

// DataPaths are the data volume's pgdata/ and the snapshot volume, both
// mounted into the upgrader pod.
// StorageRoot is the db's data volume as mounted in this pod; images live
// on the nodes, which the cluster manages.
func (g *GitRuntime) StorageRoot(context.Context) (string, error) {
	return g.DataDir, nil
}

func (g *GitRuntime) DataPaths() (pgdata, snapshots string) {
	return g.PGDataDir(), g.snapshotRoot()
}

// Apply commits the running switches of desired and waits on the cluster
// until the workloads show them: Stop off (no pod left), the images
// published when Pull is set, then Start on at the repository's version
// and ready. Recreate needs nothing more: the GitOps tool applies the
// repository's version.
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
		version, err := CommitShort(g.RepoDir)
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
		if _, err := g.commit("upgrade: "+what, func() error { return g.setRunning(d.Start, true) }); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageStart, fmt.Errorf("%s: %w", what, err), "")
		}
		if err := g.await(ctx, what, d.Start, true, timeout); err != nil {
			return upgrade.ApplyFailed(upgrade.ApplyStageStart, err, "")
		}
	}
	return nil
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
			Ready   bool   `json:"ready"`
			ImageID string `json:"imageID"`
			State   struct {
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
		return 0, fmt.Errorf("Service %s has no port", service)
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
				c.Close()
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
			imageID, resolveErr = resolve(repository(image) + "@" + digest)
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

// Handover stages the target (its images are published, its chart
// renders), runs plan.Commit (the marker phase), then commits the target's
// version and chart: the rollout replaces this pod with the target's
// upgrader, which resumes from the marker. This pod waits for that until the
// deadline; when the rollout does not come (a failed sync, a missing
// image) it fails, and the upgrader takes its normal recovery path.
func (g *GitRuntime) Handover(ctx context.Context, plan upgrade.HandoverPlan) error {
	target := plan.CommitSHA
	if len(target) > 8 {
		target = target[:8]
	}
	if err := g.ensureClone(); err != nil {
		return upgrade.HandoverFailed(upgrade.HandoverStageProcure, fmt.Errorf("clone site repository: %w", err))
	}
	for _, ref := range g.Images(target) {
		ok, err := g.imageExists(ref)
		if err != nil {
			return upgrade.HandoverFailed(upgrade.HandoverStageProcure, err)
		}
		if !ok {
			return upgrade.HandoverFailed(upgrade.HandoverStageProcure, fmt.Errorf("image %s does not exist", ref))
		}
	}
	check := filepath.Join(os.TempDir(), "chart-check")
	_ = os.RemoveAll(check)
	if err := g.ChartFrom(target, check); err != nil {
		return upgrade.HandoverFailed(upgrade.HandoverStageProcure, fmt.Errorf("chart of %s: %w", target, err))
	}
	if plan.Commit != nil {
		if err := plan.Commit(); err != nil {
			return upgrade.HandoverFailed(upgrade.HandoverStageCommit, err)
		}
	}
	return upgrade.HandoverFailed(upgrade.HandoverStageTransfer, g.moveVersion(ctx, target, "handover"))
}

// moveVersion commits version's commitShort and chart to the site
// repository, keeping every other value (the running switches, maintenance)
// as they are, and waits until the deadline for that version's upgrader pod
// to replace this one. It returns only on failure: the replacement ends this
// process. Handover moves to the target; ReturnToSource back to the source.
func (g *GitRuntime) moveVersion(ctx context.Context, version, why string) error {
	rev, err := g.commit(fmt.Sprintf("upgrade -> %s: %s", version, why), func() error {
		if err := SetCommitShort(g.RepoDir, version); err != nil {
			return err
		}
		return g.ChartFrom(version, g.RepoDir)
	})
	if err != nil {
		return err
	}
	g.logf("Committed %s as %.8s; waiting for the upgrader of %s to replace this pod", version, rev, version)
	deadline := g.HandoverDeadline
	if deadline == 0 {
		deadline = g.Timeout
	}
	wctx, cancel := context.WithTimeout(ctx, deadline)
	defer cancel()
	for wctx.Err() == nil {
		_ = g.Kube.AwaitChange(wctx, fmt.Sprintf("/apis/apps/v1/namespaces/%s/deployments/upgrader", g.Namespace))
	}
	state := ""
	if g.GitOps != nil {
		if _, s, err := g.GitOps.Applied(rev); err == nil {
			state = s
		}
	}
	return fmt.Errorf("the upgrader of %s did not replace this pod within %s (GitOps: %s)", version, deadline, state)
}

// ReturnToSource puts the site back at the source version during a
// rollback, after the snapshot restore and before anything starts the source
// services: one commit of the source's commitShort and chart that keeps the
// running switches (app, worker and rest off) and the maintenance page as
// they are, so the GitOps tool starts no source service before the source
// upgrader does. That upgrader replaces this pod, resumes the rollback from
// the marker and finds the site at the source, where this returns at once.
func (g *GitRuntime) ReturnToSource(ctx context.Context, sourceSHA string) error {
	source := sourceSHA
	if len(source) > 8 {
		source = source[:8]
	}
	if err := g.ensureClone(); err != nil {
		return fmt.Errorf("clone site repository: %w", err)
	}
	if _, err := g.git("fetch", "-q", "origin"); err != nil {
		return fmt.Errorf("update site repository: %w", err)
	}
	if _, err := g.git("reset", "-q", "--hard", "@{u}"); err != nil {
		return fmt.Errorf("update site repository: %w", err)
	}
	if current, err := CommitShort(g.RepoDir); err == nil && current == source {
		g.logf("The site runs the source version %s", source)
		return nil
	}
	return g.moveVersion(ctx, source, "rollback to the source")
}
