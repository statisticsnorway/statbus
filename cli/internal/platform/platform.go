// Package platform is the one place sb decides which platform a verb serves:
// a server (Docker Compose on the host, systemd running the upgrader) or
// Kubernetes (the site's GitOps repository, the statbus-upgrader pod).
//
// Two modes. Forced: --server or --k8s names the platform, taken as stated;
// detection does not run, even where the environment says otherwise, so a
// test or an operator gets exactly the path they named, and a path run in
// the wrong place fails with its own message. Auto: Detect reads the
// environment and names its evidence; it never guesses, and it fails when
// the evidence is ambiguous or absent.
//
// Detection, the choice and each platform's path are separate blocks:
// Detect and Choose take the environment as a value, so every combination
// is testable, including ones that never occur on a real host.
package platform

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
)

// Platform is where StatBus runs.
type Platform string

const (
	// Server is StatBus in Docker Compose on one host, its upgrader a
	// systemd user unit.
	Server Platform = "server"
	// Kubernetes is StatBus as a Helm chart applied by a GitOps tool, its
	// upgrader the statbus-upgrader pod.
	Kubernetes Platform = "k8s"
)

// PodVariable is set by the chart in the statbus-upgrader pod
// (helm/statbus/templates/upgrader.yaml) to PodValue: the evidence that sb
// runs on Kubernetes, in the site's host.
const (
	PodVariable = "STATBUS_PLATFORM"
	PodValue    = "kubernetes"
)

// InUpgraderPod is whether this process runs in the statbus-upgrader pod,
// the site's host on Kubernetes. The verbs that run at the site's host
// (upgrade, the upgrader daemon, support, cert, the upgrade's post-upgrade
// fixup) ask only this, so a server takes the server path whatever else is
// on PATH: an operator's kubectl with a current context leaves a server a
// server. Full detection (Current), with its ambiguity error and question,
// is for the verbs run from a workstation: sb install and sb k8s.
func InUpgraderPod() bool { return os.Getenv(PodVariable) == PodValue }

// Env is what detection reads: the process environment, programs on PATH
// and files. OS is the real one; tests give their own.
type Env interface {
	Getenv(key string) string
	LookPath(file string) (string, error)
	ReadFile(path string) ([]byte, error)
}

// Detection is what Detect found: the platform, or an error saying why
// none could be named, and the evidence either way.
type Detection struct {
	Platform Platform
	// InPod is the statbus-upgrader pod: Kubernetes, at the site's host.
	InPod bool
	// Ambiguous: both kinds of evidence; an interactive caller asks which
	// (sb install's platform question, as install.sh asks it).
	Ambiguous bool
	Evidence  []string
	Err       error
}

// Detect names the platform from env. The upgrader pod's variable decides
// alone. Elsewhere docker on PATH is a server's evidence, and kubectl on
// PATH with a current context a Kubernetes workstation's; exactly one kind
// names the platform, both or none is an error.
func Detect(env Env) Detection {
	if v := env.Getenv(PodVariable); v == PodValue {
		return Detection{Platform: Kubernetes, InPod: true,
			Evidence: []string{PodVariable + "=" + PodValue + ": the statbus-upgrader pod"}}
	}
	var server, k8s []string
	if p, err := env.LookPath("docker"); err == nil {
		server = append(server, "docker on PATH ("+p+")")
	}
	if p, err := env.LookPath("kubectl"); err == nil {
		if ctx, file := currentContext(env); ctx != "" {
			k8s = append(k8s, "kubectl on PATH ("+p+") with current context "+ctx+" ("+file+")")
		}
	}
	evidence := append(append([]string{}, server...), k8s...)
	switch {
	case len(server) > 0 && len(k8s) > 0:
		return Detection{Evidence: evidence, Ambiguous: true, Err: fmt.Errorf(
			"this machine looks like both a server (%s) and a Kubernetes workstation (%s): say which with --server or --k8s",
			strings.Join(server, ", "), strings.Join(k8s, ", "))}
	case len(server) > 0:
		return Detection{Platform: Server, Evidence: evidence}
	case len(k8s) > 0:
		return Detection{Platform: Kubernetes, Evidence: evidence}
	}
	return Detection{Err: fmt.Errorf(
		"no platform found: no docker on PATH (a server) and no kubectl with a current context (a Kubernetes workstation), and %s is not %s (the upgrader pod): install what the platform needs, or say which with --server or --k8s",
		PodVariable, PodValue)}
}

// currentContext is kubectl's current context and the file naming it: the
// first file of KUBECONFIG (a list) that names one, else ~/.kube/config.
func currentContext(env Env) (ctx, file string) {
	files := filepath.SplitList(env.Getenv("KUBECONFIG"))
	if len(files) == 0 {
		if home := env.Getenv("HOME"); home != "" {
			files = []string{filepath.Join(home, ".kube", "config")}
		}
	}
	for _, f := range files {
		data, err := env.ReadFile(f)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(data), "\n") {
			if v, ok := strings.CutPrefix(l, "current-context:"); ok {
				if v = strings.Trim(strings.TrimSpace(v), `"'`); v != "" {
					return v, f
				}
			}
		}
	}
	return "", ""
}

// Choice is the platform a verb serves: forced by a flag, or detected.
type Choice struct {
	Platform Platform
	// Forced names the flag that chose it ("--server", "--k8s"); empty
	// when Detection chose.
	Forced string
	// Detection is what Detect found; nil when the choice was forced
	// (detection did not run).
	Detection *Detection
	// InPod is the statbus-upgrader pod.
	InPod bool
}

// Flag is the command-line flag that forces p.
func Flag(p Platform) string { return "--" + string(p) }

// Choose is forced when forced is a platform, without detecting: InPod
// then still reads the pod's variable, since a path in the pod needs it.
// Otherwise it is Detect's platform, or its error.
func Choose(forced Platform, env Env) (Choice, error) {
	if forced != "" {
		return Choice{Platform: forced, Forced: Flag(forced), InPod: env.Getenv(PodVariable) == PodValue}, nil
	}
	d := Detect(env)
	if d.Err != nil {
		return Choice{Detection: &d}, d.Err
	}
	return Choice{Platform: d.Platform, Detection: &d, InPod: d.InPod}, nil
}

// OS is the process's environment.
type OS struct{}

func (OS) Getenv(key string) string             { return os.Getenv(key) }
func (OS) LookPath(file string) (string, error) { return exec.LookPath(file) }
func (OS) ReadFile(path string) ([]byte, error) { return os.ReadFile(path) }

var (
	mu     sync.Mutex
	forced Platform
	chosen *Choice
	err    error
)

// Force makes p the process's platform, as --server or --k8s does; ""
// leaves the choice to detection. It forgets an earlier choice.
func Force(p Platform) {
	mu.Lock()
	defer mu.Unlock()
	forced, chosen, err = p, nil, nil
}

// ForcedFlag is the flag that forced the process's platform ("--server",
// "--k8s"), empty when detection decides. A command repeated for the
// operator carries it, so it runs the same platform's path again.
func ForcedFlag() string {
	mu.Lock()
	defer mu.Unlock()
	if forced == "" {
		return ""
	}
	return Flag(forced)
}

// Current is the process's choice: the forced platform, else what Detect
// finds in the process's environment, decided once.
func Current() (Choice, error) {
	mu.Lock()
	defer mu.Unlock()
	if chosen == nil {
		c, e := Choose(forced, OS{})
		chosen, err = &c, e
	}
	return *chosen, err
}

// IsKubernetes is whether the process serves Kubernetes. Where detection
// cannot name a platform it is false: a verb whose path depends on the
// platform asks Current first and stops on its error.
func IsKubernetes() bool {
	c, e := Current()
	return e == nil && c.Platform == Kubernetes
}
