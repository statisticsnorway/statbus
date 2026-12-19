// Package k8s turns a site's generated configuration into the Kubernetes
// objects the StatBus Helm chart (helm/statbus) reads.
//
// Principle (task 3rpv14, L11): the cluster runs exactly what Docker Compose
// runs. Configuration is generated once, by `sb config generate`, into .env,
// .env.credentials and caddy/config/. This package does not re-type any of
// it: it loads the project's Compose files with the Compose loader itself
// and stores each service's resolved environment as Secret
// statbus-env-<service>, so a key added to a Compose file reaches the
// cluster with no change here.
package k8s

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"

	"github.com/compose-spec/compose-go/v2/cli"
	"github.com/statisticsnorway/statbus/cli/internal/config"
	"github.com/statisticsnorway/statbus/cli/internal/dotenv"
)

// Services are the Compose services the chart runs, one workload each.
var Services = []string{"db", "rest", "app", "worker", "proxy"}

// Object is one Kubernetes manifest, written as JSON (valid YAML).
type Object struct {
	Name     string // file name in the output directory
	Manifest map[string]any
	Secret   bool // holds credentials; never committed unencrypted
}

// dbMemoryKeys are the db environment keys the chart's db.memory owns.
var dbMemoryKeys = []string{"DB_MEM_LIMIT", "DB_SHM_SIZE", "DB_MEM_RESERVATION",
	"DB_SHARED_BUFFERS", "DB_MAINTENANCE_WORK_MEM", "DB_EFFECTIVE_CACHE_SIZE",
	"DB_WORK_MEM", "DB_TEMP_BUFFERS", "DB_WAL_BUFFERS", "DB_MAX_CONNECTIONS",
	"DB_MAX_WAL_SIZE", "DB_MIN_WAL_SIZE"}

// Render returns the objects for the site in projDir, for namespace ns.
func Render(ctx context.Context, projDir, ns string) ([]Object, error) {
	for _, rel := range []string{".env", ".env.credentials", "caddy/config"} {
		if _, err := os.Stat(filepath.Join(projDir, rel)); err != nil {
			return nil, fmt.Errorf("%s missing in %s: run ./sb config generate first", rel, projDir)
		}
	}
	envs, err := ServiceEnvironments(ctx, projDir)
	if err != nil {
		return nil, err
	}
	objs := serviceSecrets(envs, ns, Services)

	site, err := SiteFiles(projDir, ns)
	if err != nil {
		return nil, err
	}
	objs = append(objs, site...)

	// PostgreSQL's server files (start-postgres.sh, init-db.sh,
	// postgresql.conf, pg_hba.conf) are the checkout's, read by the db pod
	// from the upgrader's home volume: they change with the version, so
	// they are not sealed here.

	maint, err := dirFiles(filepath.Join(projDir, "ops", "maintenance"), []string{"maintenance.html", "contact.js"})
	if err != nil {
		return nil, err
	}
	objs = append(objs, Object{Name: "maintenance-page.json", Manifest: configMap(ns, "statbus-maintenance-page", maint)})
	return objs, nil
}

// SiteFiles are the objects holding the site's own files from the checkout
// at projDir, for namespace ns: Secret statbus-project-files, ConfigMap
// statbus-caddy-config and Secret statbus-custom-certs. The install seals
// them from the workstation's first settings; afterwards the upgrader
// writes them from its checkout, the site's one home of its settings
// (GitRuntime writeSettings).
func SiteFiles(projDir, ns string) ([]Object, error) {
	files, err := projectFiles(projDir)
	if err != nil {
		return nil, err
	}
	objs := []Object{{Name: "project-files.json", Manifest: secret(ns, "statbus-project-files", files), Secret: true}}

	caddy, err := dirFiles(filepath.Join(projDir, "caddy", "config"), config.CaddyConfigFiles)
	if err != nil {
		return nil, err
	}
	objs = append(objs, Object{Name: "caddy-config.json", Manifest: configMap(ns, "statbus-caddy-config", caddy)})

	// A provided certificate (sb cert install puts it in
	// caddy/data/custom-certs/, Caddy reads /data/custom-certs/) travels as
	// a Secret mounted at the same path; the key never sits in a ConfigMap.
	certs := map[string]string{}
	certDir := filepath.Join(projDir, "caddy", "data", "custom-certs")
	if entries, err := os.ReadDir(certDir); err == nil {
		for _, e := range entries {
			if e.Type().IsRegular() {
				data, err := os.ReadFile(filepath.Join(certDir, e.Name()))
				if err != nil {
					return nil, err
				}
				certs[e.Name()] = string(data)
			}
		}
	}
	objs = append(objs, Object{Name: "custom-certs.json", Manifest: secret(ns, "statbus-custom-certs", certs), Secret: true})
	return objs, nil
}

// ServiceSecrets are the Secrets statbus-env-<svc> of services, for
// namespace ns: each the environment Docker Compose gives that service from
// the checkout at projDir (its .env), as Render seals them for an install
// and the upgrader writes them when it recreates the services.
func ServiceSecrets(ctx context.Context, projDir, ns string, services []string) ([]Object, error) {
	envs, err := ServiceEnvironments(ctx, projDir)
	if err != nil {
		return nil, err
	}
	return serviceSecrets(envs, ns, services), nil
}

func serviceSecrets(envs map[string]map[string]string, ns string, services []string) []Object {
	// The db pod's memory settings come from chart value db.memory (the
	// pod's limit and DB_MEM_LIMIT, sized by `sb db memory-env` at start,
	// helm/statbus/templates/db.yaml), never from the machine running seal.
	for _, k := range dbMemoryKeys {
		delete(envs["db"], k)
	}
	var objs []Object
	for _, svc := range services {
		objs = append(objs, Object{
			Name:     "env-" + svc + ".json",
			Manifest: secret(ns, "statbus-env-"+svc, envs[svc]),
			Secret:   true,
		})
	}
	return objs
}

// ServiceEnvironments loads the project's Compose files the way
// `docker compose --profile all config` does (.env interpolation, all
// profiles) and returns each chart service's resolved environment.
func ServiceEnvironments(ctx context.Context, projDir string) (map[string]map[string]string, error) {
	envs, _, err := loadServices(ctx, projDir)
	return envs, err
}

// PostgrestImage is the PostgREST image Compose runs for service rest; the
// chart runs the same one (written to values-site.yaml by Seal's caller).
func PostgrestImage(ctx context.Context, projDir string) (string, error) {
	_, images, err := loadServices(ctx, projDir)
	if err != nil {
		return "", err
	}
	return images["rest"], nil
}

func loadServices(ctx context.Context, projDir string) (map[string]map[string]string, map[string]string, error) {
	opts, err := cli.NewProjectOptions(
		[]string{filepath.Join(projDir, "docker-compose.yml")},
		cli.WithWorkingDirectory(projDir),
		cli.WithEnvFiles(filepath.Join(projDir, ".env")),
		cli.WithDotEnv,
		cli.WithProfiles([]string{"all"}),
	)
	if err != nil {
		return nil, nil, fmt.Errorf("compose options: %w", err)
	}
	project, err := opts.LoadProject(ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("load compose project: %w", err)
	}
	out := map[string]map[string]string{}
	images := map[string]string{}
	for _, svc := range Services {
		s, ok := project.Services[svc]
		if !ok {
			return nil, nil, fmt.Errorf("compose service %q not found", svc)
		}
		env := map[string]string{}
		for k, v := range s.Environment {
			if v != nil {
				env[k] = *v
			}
		}
		out[svc] = env
		images[svc] = s.Image
	}
	return out, images, nil
}

// projectFiles are the files sb reads from its project directory when it
// runs in the cluster (the migrate Job): .env, .env.credentials and the
// optional .users.yml. The Job's process environment names the database
// endpoint (STATBUS_DB_HOST/PORT), so .env is stored unchanged.
func projectFiles(projDir string) (map[string]string, error) {
	files := map[string]string{}
	// .env.config too: sb in the upgrader pod reads it as on a server
	// (DEPLOYMENT_SLOT_CODE for the scheduled backup, trusted signers).
	for _, rel := range []string{".env.config", ".env", ".env.credentials", ".users.yml"} {
		data, err := os.ReadFile(filepath.Join(projDir, rel))
		if os.IsNotExist(err) && rel == ".users.yml" {
			continue
		}
		if err != nil {
			return nil, err
		}
		files[rel] = string(data)
	}
	if _, err := dotenv.Load(filepath.Join(projDir, ".env")); err != nil {
		return nil, err
	}
	return files, nil
}

// dirFiles reads the named files of dir; a missing optional file
// (contact.js exists only when an administrator contact is configured)
// is left out.
func dirFiles(dir string, names []string) (map[string]string, error) {
	files := map[string]string{}
	for _, name := range names {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if os.IsNotExist(err) && name == "contact.js" {
			continue
		}
		if err != nil {
			return nil, err
		}
		files[name] = string(data)
	}
	return files, nil
}

func meta(ns, name string) map[string]any {
	return map[string]any{
		"name":      name,
		"namespace": ns,
		"labels":    map[string]any{"app.kubernetes.io/part-of": "statbus"},
	}
}

func secret(ns, name string, data map[string]string) map[string]any {
	enc := map[string]any{}
	for _, k := range sortedKeys(data) {
		enc[k] = base64.StdEncoding.EncodeToString([]byte(data[k]))
	}
	return map[string]any{"apiVersion": "v1", "kind": "Secret", "type": "Opaque", "metadata": meta(ns, name), "data": enc}
}

func configMap(ns, name string, data map[string]string) map[string]any {
	d := map[string]any{}
	for k, v := range data {
		d[k] = v
	}
	return map[string]any{"apiVersion": "v1", "kind": "ConfigMap", "metadata": meta(ns, name), "data": d}
}

func sortedKeys(m map[string]string) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// Write stores the objects in dir, one JSON file each, readable only by
// the owner because Secrets hold credentials.
func Write(dir string, objs []Object) error {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	for _, o := range objs {
		data, err := json.MarshalIndent(o.Manifest, "", "  ")
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dir, o.Name), append(data, '\n'), 0600); err != nil {
			return err
		}
	}
	return nil
}
