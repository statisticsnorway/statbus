package platform

import (
	"errors"
	"os"
	"strings"
	"testing"
)

// fakeEnv is a declared environment: variables, programs on PATH and files.
type fakeEnv struct {
	vars  map[string]string
	path  map[string]bool
	files map[string]string
	// looked records every program Detect looked for.
	looked []string
}

func (f *fakeEnv) Getenv(k string) string { return f.vars[k] }
func (f *fakeEnv) LookPath(p string) (string, error) {
	f.looked = append(f.looked, p)
	if f.path[p] {
		return "/usr/bin/" + p, nil
	}
	return "", errors.New("not found")
}
func (f *fakeEnv) ReadFile(p string) ([]byte, error) {
	if s, ok := f.files[p]; ok {
		return []byte(s), nil
	}
	return nil, os.ErrNotExist
}

// env declares a machine: in the pod, docker, kubectl, and a kubeconfig
// with a current context.
func env(pod, docker, kubectl, context bool) *fakeEnv {
	f := &fakeEnv{vars: map[string]string{"HOME": "/home/op"}, path: map[string]bool{}, files: map[string]string{}}
	if pod {
		f.vars[PodVariable] = PodValue
	}
	f.path["docker"] = docker
	f.path["kubectl"] = kubectl
	if context {
		f.files["/home/op/.kube/config"] = "apiVersion: v1\ncurrent-context: site-admin\n"
	}
	return f
}

// Each detection rule names its platform and evidence; the ambiguous and
// the empty machine fail, saying to pass a flag.
func TestDetectNamesThePlatformAndItsEvidence(t *testing.T) {
	cases := []struct {
		name     string
		env      *fakeEnv
		want     Platform
		inPod    bool
		evidence string
		err      string
	}{
		{"the upgrader pod", env(true, false, false, false), Kubernetes, true, "STATBUS_PLATFORM=kubernetes: the statbus-upgrader pod", ""},
		{"the pod's variable decides alone", env(true, true, true, true), Kubernetes, true, "STATBUS_PLATFORM=kubernetes", ""},
		{"a server", env(false, true, false, false), Server, false, "docker on PATH (/usr/bin/docker)", ""},
		{"a server with kubectl but no context", env(false, true, true, false), Server, false, "docker on PATH", ""},
		{"a Kubernetes workstation", env(false, false, true, true), Kubernetes, false, "kubectl on PATH (/usr/bin/kubectl) with current context site-admin (/home/op/.kube/config)", ""},
		{"both", env(false, true, true, true), "", false, "docker on PATH", "looks like both a server (docker on PATH (/usr/bin/docker)) and a Kubernetes workstation"},
		{"neither", env(false, false, false, false), "", false, "", "no platform found"},
		{"kubectl without a context", env(false, false, true, false), "", false, "", "no platform found"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			d := Detect(c.env)
			if d.Platform != c.want || d.InPod != c.inPod {
				t.Fatalf("Detect = %s (in pod %v), want %s (in pod %v)", d.Platform, d.InPod, c.want, c.inPod)
			}
			if c.evidence != "" && !strings.Contains(strings.Join(d.Evidence, "; "), c.evidence) {
				t.Fatalf("evidence %q, want it to name %q", d.Evidence, c.evidence)
			}
			if c.err == "" && d.Err != nil {
				t.Fatalf("Detect failed: %v", d.Err)
			}
			if c.err != "" && (d.Err == nil || !strings.Contains(d.Err.Error(), c.err) || !strings.Contains(d.Err.Error(), "--server or --k8s")) {
				t.Fatalf("Detect error %v, want one naming %q and the flags", d.Err, c.err)
			}
		})
	}
}

// KUBECONFIG names the files kubectl reads; the first one naming a
// current context is the evidence.
func TestDetectReadsKubeconfigsCurrentContext(t *testing.T) {
	f := env(false, false, true, false)
	f.vars["KUBECONFIG"] = "/a/none:/b/site"
	f.files["/a/none"] = "apiVersion: v1\ncurrent-context: \"\"\n"
	f.files["/b/site"] = "current-context: \"statbus-site\"\n"
	d := Detect(f)
	if d.Platform != Kubernetes || !strings.Contains(strings.Join(d.Evidence, ""), "current context statbus-site (/b/site)") {
		t.Fatalf("Detect = %s %q", d.Platform, d.Evidence)
	}
}

// A forced platform is taken as stated, even against the environment, and
// detection does not run.
func TestChooseForcedSkipsDetection(t *testing.T) {
	for _, c := range []struct {
		forced Platform
		env    *fakeEnv
		inPod  bool
	}{
		{Server, env(true, false, false, false), true},       // --server in the pod
		{Kubernetes, env(false, true, false, false), false},  // --k8s on a server
		{Server, env(false, true, true, true), false},        // --server where detection is ambiguous
		{Kubernetes, env(false, false, false, false), false}, // --k8s where nothing is found
	} {
		got, err := Choose(c.forced, c.env)
		if err != nil {
			t.Fatalf("Choose(%s): %v", c.forced, err)
		}
		if got.Platform != c.forced || got.Forced != "--"+string(c.forced) || got.Detection != nil || got.InPod != c.inPod {
			t.Fatalf("Choose(%s) = %+v, want it forced, undetected, in pod %v", c.forced, got, c.inPod)
		}
		if len(c.env.looked) != 0 {
			t.Fatalf("Choose(%s) looked for %v: detection ran", c.forced, c.env.looked)
		}
	}
}

// Unforced, Choose is detection's platform or its error.
func TestChooseAutoIsDetection(t *testing.T) {
	got, err := Choose("", env(false, true, false, false))
	if err != nil || got.Platform != Server || got.Forced != "" || got.Detection == nil {
		t.Fatalf("Choose auto on a server = %+v, %v", got, err)
	}
	got, err = Choose("", env(false, true, true, true))
	if err == nil || got.Platform != "" || got.Detection == nil {
		t.Fatalf("Choose auto where ambiguous = %+v, %v; want the detection's error", got, err)
	}
}

// Force sets the process's choice; IsKubernetes follows it.
func TestForceSetsTheProcesssChoice(t *testing.T) {
	t.Cleanup(func() { Force("") })
	Force(Kubernetes)
	if c, err := Current(); err != nil || c.Platform != Kubernetes || c.Forced != "--k8s" || !IsKubernetes() {
		t.Fatalf("after Force(k8s): %+v, %v", c, err)
	}
	Force(Server)
	if c, err := Current(); err != nil || c.Platform != Server || IsKubernetes() {
		t.Fatalf("after Force(server): %+v, %v", c, err)
	}
}
