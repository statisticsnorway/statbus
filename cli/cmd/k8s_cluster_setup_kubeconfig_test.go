package cmd

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// --api-server names the Kube API address the StatBus administrator
// reaches, when it differs from the cluster team's own (a VPN, a tunnel, a
// load balancer in front of the API): the kubeconfig sent back carries it,
// and without it the current context's address.
func TestSiteKubeconfigServer(t *testing.T) {
	dir := t.TempDir()
	fake := "#!/bin/sh\ncase \"$*\" in\n" +
		"  *cluster.server*) echo https://10.0.0.1:6443 ;;\n" +
		"  *certificate-authority-data*) echo Q0E= ;;\n" +
		"  *create\\ token*) echo tok ;;\n" +
		"esac\n"
	if err := os.WriteFile(filepath.Join(dir, "kubectl"), []byte(fake), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	saved := clusterSetup.apiServer
	t.Cleanup(func() { clusterSetup.apiServer = saved })
	for _, c := range []struct{ flag, want string }{
		{"", "https://10.0.0.1:6443"},
		{"https://api.example.org:6443", "https://api.example.org:6443"},
	} {
		clusterSetup.apiServer = c.flag
		path := filepath.Join(dir, "admin.kubeconfig")
		if err := writeSiteKubeconfig("statbus", path); err != nil {
			t.Fatal(err)
		}
		data, _ := os.ReadFile(path)
		if !strings.Contains(string(data), `server: "`+c.want+`"`) {
			t.Fatalf("--api-server %q: kubeconfig\n%s\nwant server %s", c.flag, data, c.want)
		}
	}
}
