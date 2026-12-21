package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// fixtureRepo is a StatBus-like repository with one commit, cloned by the
// first start as it clones StatBus.
func fixtureRepo(t *testing.T) (repo, short string) {
	t.Helper()
	repo = filepath.Join(t.TempDir(), "statbus.git")
	git := func(args ...string) string {
		out, err := exec.Command("git", append([]string{"-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.org", "-c", "commit.gpgsign=false"}, args...)...).CombinedOutput()
		if err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
		return strings.TrimSpace(string(out))
	}
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	git("init", "--quiet")
	if err := os.WriteFile(filepath.Join(repo, "README"), []byte("statbus\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	git("add", "README")
	git("commit", "--quiet", "-m", "first")
	return repo, git("rev-parse", "--short=8", "HEAD")
}

func runDirect(ident, dir string, argv ...string) error {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Dir = dir
	if out, err := cmd.CombinedOutput(); err != nil {
		return errors.New(strings.Join(argv, " ") + ": " + err.Error() + ": " + string(out))
	}
	return nil
}

// A fresh pod: the first start clones the site's version (COMMIT_SHORT of
// the sealed .env), seeds the checkout with the sealed files, fetches that
// version's sb and runs ./sb install there. Once the unit is enabled it
// does nothing.
func TestFirstStartInstallsOnce(t *testing.T) {
	repo, short := fixtureRepo(t)
	home := t.TempDir()
	sealed := t.TempDir()
	for name, body := range map[string]string{".env": "COMMIT_SHORT=" + short + "\nSITE=x\n", ".env.credentials": "SECRET=s\n", ".users.yml": "- a\n"} {
		if err := os.WriteFile(filepath.Join(sealed, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	// The provided certificate, as kubelet mounts Secret statbus-custom-certs.
	certs := t.TempDir()
	if err := os.WriteFile(filepath.Join(certs, "site.crt"), []byte("CERT"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("..2026", filepath.Join(certs, "..data")); err != nil {
		t.Fatal(err)
	}
	// Volume db-backups is mounted at ~/statbus/dbdumps (the chart), so the
	// checkout's directory exists before the clone, holding the dumps.
	dump := filepath.Join(home, "statbus", "dbdumps", "x_2026.pg_dump")
	if err := os.MkdirAll(filepath.Dir(dump), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dump, []byte("DUMP"), 0o600); err != nil {
		t.Fatal(err)
	}
	var fetched, ran []string
	f := firstStart{
		home: home, repo: repo, registry: "registry.example.org/statbus", projectFiles: sealed, customCerts: certs, arch: "amd64", user: "statbus",
		run: func(ident, dir string, argv ...string) error {
			if argv[0] == "./sb" {
				ran = append(ran, dir+" "+strings.Join(argv, " "))
				return nil
			}
			return runDirect(ident, dir, argv...)
		},
		fetchSb: func(ref, arch, dest string) error {
			fetched = append(fetched, ref+" "+arch)
			return os.WriteFile(dest, []byte("#!/bin/sh\n"), 0o755)
		},
	}
	if err := f.Do(); err != nil {
		t.Fatal(err)
	}
	checkout := filepath.Join(home, "statbus")
	head, err := exec.Command("git", "-C", checkout, "rev-parse", "--short=8", "HEAD").Output()
	if err != nil || strings.TrimSpace(string(head)) != short {
		t.Fatalf("HEAD %q %v, want %s", head, err, short)
	}
	for _, name := range []string{".env", ".env.credentials", ".users.yml", "README"} {
		if _, err := os.Stat(filepath.Join(checkout, name)); err != nil {
			t.Fatalf("%s not seeded: %v", name, err)
		}
	}
	if data, err := os.ReadFile(dump); err != nil || string(data) != "DUMP" {
		t.Fatalf("the backups volume's dump: %q %v", data, err)
	}
	if data, err := os.ReadFile(filepath.Join(checkout, "caddy", "data", "custom-certs", "site.crt")); err != nil || string(data) != "CERT" {
		t.Fatalf("certificate not seeded where sb cert install puts it: %q %v", data, err)
	}
	if entries, _ := os.ReadDir(filepath.Join(checkout, "caddy", "data", "custom-certs")); len(entries) != 1 {
		t.Fatalf("custom-certs holds %d entries, want the one key", len(entries))
	}
	if len(fetched) != 1 || fetched[0] != "registry.example.org/statbus/statbus-sb:"+short+" amd64" {
		t.Fatalf("fetched %v", fetched)
	}
	// The generated files (caddy/config/ and .env) are made in the checkout
	// before the install, as a server's install makes them (skjn5m: the
	// upgrader writes statbus-caddy-config from caddy/config/).
	if len(ran) != 2 || ran[0] != checkout+" ./sb config generate" || ran[1] != checkout+" ./sb install" {
		t.Fatalf("ran %v", ran)
	}

	// ./sb install enabled the unit: later starts are boots.
	if err := os.MkdirAll(filepath.Join(home, ".config", "statbus-upgrader", "enabled"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(home, ".config", "statbus-upgrader", "enabled", "statbus-upgrader@statbus.service"), nil, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(checkout, ".env"), []byte("COMMIT_SHORT=newer\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := f.Do(); err != nil {
		t.Fatal(err)
	}
	if len(ran) != 2 || len(fetched) != 1 {
		t.Fatalf("an installed pod ran the install again: ran %v fetched %v", ran, fetched)
	}
	if data, _ := os.ReadFile(filepath.Join(checkout, ".env")); string(data) != "COMMIT_SHORT=newer\n" {
		t.Fatalf("the sealed .env overwrote the checkout's: %q", data)
	}
}

// A first start that failed after the clone (here: ./sb install) resumes
// at the next start without cloning again.
func TestFirstStartResumes(t *testing.T) {
	repo, short := fixtureRepo(t)
	home := t.TempDir()
	sealed := t.TempDir()
	_ = os.WriteFile(filepath.Join(sealed, ".env"), []byte("COMMIT_SHORT="+short+"\n"), 0o600)
	_ = os.WriteFile(filepath.Join(sealed, ".env.credentials"), []byte("S=1\n"), 0o600)
	installs := 0
	f := firstStart{
		home: home, repo: repo, registry: "r", projectFiles: sealed, arch: "arm64", user: "statbus",
		run: func(ident, dir string, argv ...string) error {
			if argv[0] == "./sb" && argv[1] == "install" {
				installs++
				if installs == 1 {
					return errors.New("./sb install: exit status 1")
				}
				return nil
			}
			if argv[0] == "./sb" {
				return nil
			}
			if argv[0] == "git" && argv[1] == "clone" && installs > 0 {
				t.Fatal("cloned again")
			}
			return runDirect(ident, dir, argv...)
		},
		fetchSb: func(ref, arch, dest string) error { return os.WriteFile(dest, nil, 0o755) },
	}
	if err := f.Do(); err == nil {
		t.Fatal("the failed install was not reported")
	}
	// The pod that resumes has the chart's current repository, the site's
	// mirror (cdmzy6): a pod of an older revision made the clone, with
	// github.com. The checkout's origin is the current one.
	f.repo = filepath.Join(t.TempDir(), "mirror.git")
	if err := f.Do(); err != nil {
		t.Fatal(err)
	}
	if installs != 2 {
		t.Fatalf("installs %d", installs)
	}
	origin, err := exec.Command("git", "-C", filepath.Join(home, "statbus"), "remote", "get-url", "origin").Output()
	if err != nil || strings.TrimSpace(string(origin)) != f.repo {
		t.Fatalf("origin %q %v, want %s", origin, err, f.repo)
	}
}

// Without COMMIT_SHORT in the sealed .env there is no version to install.
func TestFirstStartNeedsTheSealedVersion(t *testing.T) {
	sealed := t.TempDir()
	_ = os.WriteFile(filepath.Join(sealed, ".env"), []byte("SITE=x\n"), 0o600)
	f := firstStart{home: t.TempDir(), repo: "r", registry: "r", projectFiles: sealed, user: "statbus"}
	if err := f.Do(); err == nil || !strings.Contains(err.Error(), "COMMIT_SHORT") {
		t.Fatalf("%v", err)
	}
}

// A first start stopped after the clone's .git was moved into ~/statbus and
// before the checkout: the next start reaches the site's version with its
// tree, as an uninterrupted first start does. The repository's default
// branch has moved past the site's version, as it has on a real site.
func TestFirstStartAfterInterruptedCheckout(t *testing.T) {
	repo, short := fixtureRepo(t)
	if err := os.WriteFile(filepath.Join(repo, "NEWER"), []byte("later\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"add", "NEWER"}, {"-c", "user.name=t", "-c", "user.email=t@example.org", "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "later"}} {
		if out, err := exec.Command("git", append([]string{"-C", repo}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	home := t.TempDir()
	sealed := t.TempDir()
	_ = os.WriteFile(filepath.Join(sealed, ".env"), []byte("COMMIT_SHORT="+short+"\n"), 0o600)
	_ = os.WriteFile(filepath.Join(sealed, ".env.credentials"), []byte("S=1\n"), 0o600)
	// The state the stopped pod left: .git in place, nothing checked out.
	checkout := filepath.Join(home, "statbus")
	clone := filepath.Join(home, ".statbus-clone")
	if out, err := exec.Command("git", "clone", "--quiet", "--no-checkout", repo, clone).CombinedOutput(); err != nil {
		t.Fatalf("clone: %v\n%s", err, out)
	}
	if err := os.MkdirAll(checkout, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(clone, ".git"), filepath.Join(checkout, ".git")); err != nil {
		t.Fatal(err)
	}
	var fetched []string
	f := firstStart{
		home: home, repo: repo, registry: "r", projectFiles: sealed, arch: "amd64", user: "statbus",
		run: func(ident, dir string, argv ...string) error {
			if argv[0] == "./sb" {
				return nil
			}
			return runDirect(ident, dir, argv...)
		},
		fetchSb: func(ref, arch, dest string) error {
			fetched = append(fetched, ref)
			return os.WriteFile(dest, nil, 0o755)
		},
	}
	if err := f.Do(); err != nil {
		t.Fatal(err)
	}
	head, err := exec.Command("git", "-C", checkout, "rev-parse", "--short=8", "HEAD").Output()
	if err != nil || strings.TrimSpace(string(head)) != short {
		t.Fatalf("HEAD %q %v, want %s", head, err, short)
	}
	if data, err := os.ReadFile(filepath.Join(checkout, "README")); err != nil || string(data) != "statbus\n" {
		t.Fatalf("README not checked out: %q %v", data, err)
	}
	if len(fetched) != 1 || fetched[0] != "r/statbus-sb:"+short {
		t.Fatalf("fetched %v", fetched)
	}
}
