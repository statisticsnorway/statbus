package main

import (
	"fmt"
	"os"
	"os/user"
	"path/filepath"
	goruntime "runtime"
	"strings"

	"github.com/statisticsnorway/statbus/cli/internal/registry"
	"github.com/statisticsnorway/statbus/cli/internal/supervisor"
)

// The pod's first start is a server's install.sh fresh path: the checkout
// at ~/statbus, its ./sb from statbus-sb:<commit>, then ./sb install, which
// verifies the commit's signature, brings the site to that version, and
// installs and starts the upgrader's unit. It runs until the unit is
// installed and enabled, so a first start that failed halfway completes at
// the next one; afterwards the pod's start is a server's boot and only
// starts the enabled unit.
//
// What the chart gives the pod for it:
//
//	STATBUS_REPOSITORY    where the StatBus source is cloned from
//	STATBUS_REGISTRY      the registry with statbus-sb:<commit>
//	STATBUS_PROJECT_FILES the site's sealed configuration (.env,
//	                      .env.credentials, .env.config, .users.yml)
//	STATBUS_CUSTOM_CERTS  the site's provided TLS certificate (Secret
//	                      statbus-custom-certs; empty with Let's Encrypt),
//	                      which a server keeps in caddy/data/custom-certs/
//
// The version is COMMIT_SHORT of the sealed .env, the version the install
// wrote into the site repository; the pod's own spec never names a
// version, so an upgrade's commit of a new one never replaces the pod
// that performs it. The sealed files seed the checkout once, as a server's
// install writes them once; afterwards they live in the checkout and the
// upgrades regenerate .env there, as on a server.
type firstStart struct {
	home, repo, registry, projectFiles, customCerts, arch string
	user                                                  string
	run                                                   func(ident, dir string, argv ...string) error
	fetchSb                                               func(ref, arch, dest string) error
}

func newFirstStart(m *supervisor.Manager) (firstStart, error) {
	u, err := user.Current()
	if err != nil {
		return firstStart{}, err
	}
	f := firstStart{
		home:         supervisor.Home(),
		repo:         os.Getenv("STATBUS_REPOSITORY"),
		registry:     os.Getenv("STATBUS_REGISTRY"),
		projectFiles: os.Getenv("STATBUS_PROJECT_FILES"),
		customCerts:  os.Getenv("STATBUS_CUSTOM_CERTS"),
		arch:         goruntime.GOARCH,
		user:         u.Username,
		run: func(ident, dir string, argv ...string) error {
			return m.Run(ident, dir, nil, argv...)
		},
		fetchSb: func(ref, arch, dest string) error { return registry.ExtractImageFile(ref, arch, "sb", dest) },
	}
	for name, v := range map[string]string{"STATBUS_REPOSITORY": f.repo, "STATBUS_REGISTRY": f.registry, "STATBUS_PROJECT_FILES": f.projectFiles} {
		if v == "" {
			return firstStart{}, fmt.Errorf("%s is not set (the chart's upgrader settings)", name)
		}
	}
	return f, nil
}

func (f firstStart) checkout() string { return filepath.Join(f.home, "statbus") }

// installed: the upgrader's unit is enabled, as ./sb install leaves it.
func (f firstStart) installed() bool {
	_, err := os.Stat(filepath.Join(f.home, ".config", "statbus-upgrader", "enabled", "statbus-upgrader@"+f.user+".service"))
	return err == nil
}

// Do performs the first start; once the upgrader is installed it does
// nothing.
func (f firstStart) Do() error {
	if f.installed() {
		return nil
	}
	dir := f.checkout()
	commitShort, err := f.sealedVersion()
	if err != nil {
		return err
	}
	fresh := false
	if _, err := os.Stat(filepath.Join(dir, ".git")); os.IsNotExist(err) {
		fresh = true
		// ~/statbus is always created by git clone, as by install.sh. Its
		// dbdumps/ is volume db-backups' mount point, so the directory exists
		// already: the clone is made beside it and its .git moved in.
		clone := filepath.Join(f.home, ".statbus-clone")
		if err := os.RemoveAll(clone); err != nil {
			return err
		}
		if err := f.run("first-start", f.home, "git", "clone", "--quiet", "--no-checkout", f.repo, clone); err != nil {
			return err
		}
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return err
		}
		if err := os.Rename(filepath.Join(clone, ".git"), filepath.Join(dir, ".git")); err != nil {
			return err
		}
		if err := os.Remove(clone); err != nil {
			return err
		}
	}
	// Until the upgrader is installed the checkout holds the site's version
	// with its tree, whatever a stopped earlier start left: a start stopped
	// between the .git move and this checkout left .git on the clone's
	// default branch and an empty tree. --force restores the tracked files
	// and keeps the untracked ones (the seeded configuration, sb).
	if err := f.run("first-start", dir, "git", "checkout", "--quiet", "--force", "--detach", commitShort+"^{commit}"); err != nil {
		return fmt.Errorf("check out the site's version %s: %w", commitShort, err)
	}
	// The checkout fetches from the chart's repository (STATBUS_REPOSITORY),
	// the site's mirror when it has one (cdmzy6), also when a pod of an older
	// chart revision made the clone and this start resumes its install.
	if err := f.run("first-start", dir, "git", "remote", "set-url", "origin", f.repo); err != nil {
		return err
	}
	if err := f.copyConfiguration(dir); err != nil {
		return err
	}
	sb := filepath.Join(dir, "sb")
	if _, err := os.Stat(sb); fresh || os.IsNotExist(err) {
		ref := f.registry + "/statbus-sb:" + commitShort
		if err := f.fetchSb(ref, f.arch, sb); err != nil {
			return fmt.Errorf("fetch sb from %s: %w", ref, err)
		}
	}
	// The generated files (.env, caddy/config/), as a server's install
	// makes them before it starts anything: the checkout is the site's one
	// home of its settings, and the upgrader writes statbus-caddy-config
	// from its caddy/config/ (skjn5m).
	if err := f.run("first-start", dir, "./sb", "config", "generate"); err != nil {
		return err
	}
	return f.run("first-start", dir, "./sb", "install")
}

// sealedVersion is COMMIT_SHORT of the sealed .env.
func (f firstStart) sealedVersion() (string, error) {
	data, err := os.ReadFile(filepath.Join(f.projectFiles, ".env"))
	if err != nil {
		return "", fmt.Errorf("the site's sealed configuration: %w", err)
	}
	for _, line := range strings.Split(string(data), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "COMMIT_SHORT="); ok && v != "" {
			return strings.Trim(v, `"'`), nil
		}
	}
	return "", fmt.Errorf("the sealed .env names no COMMIT_SHORT; run the install (install.sh --k8s) on the workstation")
}

// copyConfiguration copies each sealed file the checkout does not have yet;
// .env and .env.credentials are required, .env.config and .users.yml
// optional.
func (f firstStart) copyConfiguration(dir string) error {
	for _, name := range []string{".env", ".env.credentials", ".env.config", ".users.yml"} {
		if _, err := os.Stat(filepath.Join(dir, name)); err == nil {
			continue
		}
		data, err := os.ReadFile(filepath.Join(f.projectFiles, name))
		if os.IsNotExist(err) && (name == ".env.config" || name == ".users.yml") {
			continue
		}
		if err != nil {
			return fmt.Errorf("the site's sealed configuration: %w", err)
		}
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o600); err != nil {
			return err
		}
	}
	return f.copyCustomCerts(dir)
}

// copyCustomCerts puts the site's provided certificate where `sb cert
// install` puts it on a server, caddy/data/custom-certs/, which `sb config
// generate` checks TLS_CERT_FILE and TLS_KEY_FILE against. A site on
// Let's Encrypt has none.
func (f firstStart) copyCustomCerts(dir string) error {
	if f.customCerts == "" {
		return nil
	}
	entries, err := os.ReadDir(f.customCerts)
	if err != nil {
		return fmt.Errorf("the site's provided certificate: %w", err)
	}
	dest := filepath.Join(dir, "caddy", "data", "custom-certs")
	for _, e := range entries {
		// A mounted Secret holds its files behind ..data links; the
		// visible names are the keys.
		if strings.HasPrefix(e.Name(), ".") {
			continue
		}
		if _, err := os.Stat(filepath.Join(dest, e.Name())); err == nil {
			continue
		}
		data, err := os.ReadFile(filepath.Join(f.customCerts, e.Name()))
		if err != nil {
			return fmt.Errorf("the site's provided certificate: %w", err)
		}
		if err := os.MkdirAll(dest, 0o700); err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dest, e.Name()), data, 0o600); err != nil {
			return err
		}
	}
	return nil
}

// runFirstStart performs the first start when the pod has its settings
// (the chart sets them all); with none of them it is a bare supervisor and
// only starts the enabled units.
func runFirstStart(m *supervisor.Manager, j *supervisor.Journal) error {
	if os.Getenv("STATBUS_REPOSITORY") == "" && os.Getenv("STATBUS_REGISTRY") == "" && os.Getenv("STATBUS_PROJECT_FILES") == "" {
		j.Supervisor("", "No first-start settings (STATBUS_REPOSITORY, STATBUS_REGISTRY, STATBUS_PROJECT_FILES); starting the enabled units only.")
		return nil
	}
	f, err := newFirstStart(m)
	if err != nil {
		return err
	}
	if f.installed() {
		return nil
	}
	j.Supervisor("", "First start: installing StatBus in "+f.checkout())
	if err := f.Do(); err != nil {
		return err
	}
	j.Supervisor("", "First start: installed.")
	return nil
}
