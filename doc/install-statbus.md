# Installing STATBUS

STATBUS installation for Ubuntu LTS servers. The harness tests fresh candidate
installation on Ubuntu 26.04 LTS. Its happy upgrade tests a previous release
upgrading to the candidate on Ubuntu 24.04 LTS because the real fleet runs 24.04.
Both Ubuntu 24.04 LTS and Ubuntu 26.04 LTS are supported. All recovery scenarios
and upgrade arcs run on Ubuntu 26.04 LTS.

## Prerequisites

Run the [server setup script](setup-ubuntu-lts.md) first — it hardens the
OS **and** creates the Linux accounts StatBus expects:

- `devops` — ops/admin user (passwordless sudo, docker group)
- `statbus` — deployment service account that owns the install (docker group,
  no sudo)

If you didn't use that script, ensure you have equivalent state: Docker +
Compose installed, git available, and a non-root Linux user that has docker
group access. That user is what you'll install StatBus under.

## Quick Start

```bash
# From your workstation — SSH as the service account, NOT as devops/ubuntu/root.
# install.sh always installs into $HOME/statbus/ of the invoking user, so
# you get /home/statbus/statbus/ if (and only if) you run it as statbus.
ssh statbus@<your-host>

# Install and configure (clones the repo and runs ./sb install end to end):
curl -fsSL https://statbus.org/install.sh | bash -s -- --channel prerelease
```

If you prefer to do it by hand instead of the bootstrap script:

```bash
ssh statbus@<your-host>
git clone https://github.com/statisticsnorway/statbus.git ~/statbus
cd ~/statbus
./sb install
```

## What It Does

`./sb install` is the unified entrypoint for first-install, repair, and dispatching a pending upgrade. It probes the install directory (the 8-state ladder in `cli/internal/install/state.go`) and routes to the right action:

- **Fresh directory** — runs the step-table: checks prerequisites (Docker, Docker Compose, Git), clones the repository, writes initial `.users.yml` and `.env.config`, generates credentials, and starts services.
- **Existing install with no pending upgrade** — runs the same step-table as an idempotent config-refresh checkpoint. Safe to re-run.
- **Scheduled upgrade pending** (a row in `public.upgrade` with state=`scheduled`) — dispatches the upgrade inline through the same pipeline the service uses (backup, checkout, migrate, restart, health-check; on failure it classifies and acts — rollback where behind target, park at target — `doc/upgrade-recovery-model.md`).
- **Stale crashed-upgrade flag** (marker present, flock free) — crash recovery: quiesces the unit, un-parks a parked row, reconciles the flag, re-probes state, and re-dispatches.
- **Live upgrade running** (flock held) — a genuinely progressing upgrade is refused, with a pointer at `journalctl --user -u 'statbus-upgrader@*' -f`; a crash-LOOPING unit is taken over SIGKILL-class and routed through crash recovery (STATBUS-039).
- **Failed row with a retained snapshot** — replays the restore (the human-gated restore re-attempt, STATBUS-111).
- **Pre-1.0 database** (no `public.upgrade` table) — refuses and points at the manual upgrade path in `doc/CLOUD.md`.

To upgrade an existing install, use the web interface: the footer's **Upgrade** button opens `/admin/upgrades`; if an upgrade fails, run `./sb install` again to recover (see [How to upgrade](upgrades.md#how-to-upgrade)). From the command line, `./sb upgrade schedule <version>` queues an upgrade, then either wait for the systemd service's next tick, or run `./sb install` to dispatch immediately.

See `doc/upgrade-timeline.md` for the full dispatch reference and concurrency contract.

## After Installation

The installer will display next steps, but in summary:

1. `cd ~/statbus`
2. Edit `.users.yml` to add admin users
3. Edit `.env.config` to configure deployment settings
4. Run `./sb config generate`
5. Run `./sb start all`
6. Run `./dev.sh create-db`

See [DEPLOYMENT.md](DEPLOYMENT.md) for detailed configuration options.

## Typical Deployment Flow

```
┌─────────────────────────────────────────┐
│  1. Provision Ubuntu 24.04/26.04 server │
└─────────────────┬───────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────┐
│  2. Run setup-ubuntu-lts.sh          │
│     (as root/sudo)                      │
│     Creates: devops (ops) + statbus     │
│     (service account), hardens OS.      │
└─────────────────┬───────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────┐
│  3. SSH as the statbus service account  │
│     (NOT devops, NOT ubuntu)            │
└─────────────────┬───────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────┐
│  4. curl install.sh | bash              │
│     Installs into /home/statbus/statbus │
│     and runs ./sb install end-to-end.   │
└─────────────────┬───────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────┐
│  5. Configure .env.config + .users.yml  │
│     Re-run ./sb install --non-interactive│
│     (it picks up from where it paused). │
└─────────────────┬───────────────────────┘
                  │
                  ▼
┌─────────────────────────────────────────┐
│  6. Services running, DB migrated.      │
│     Verify: ./sb ps ; ./sb logs proxy   │
└─────────────────────────────────────────┘
```

## Alternative: the `statbus.org/install.sh` bootstrap script

For fresh-server and rescue installs, StatBus also exposes a single-command bootstrap:

```bash
curl -fsSL https://statbus.org/install.sh | bash -s -- --channel prerelease
```

### Where the script source lives

`install.sh` lives at the root of **this** repository:

```
install.sh
```

(The script was moved here from the sibling `statbus-web` repo at commit
`08bf0420a`, "feat: move install.sh into statbus repo (public)". The
marketing site content stayed in `statbus-web`.)

### Serving chain

```
  statbus.org/install.sh
         │  (302 redirect in /etc/caddy/Caddyfile on niue.statbus.org)
         ▼
  raw.githubusercontent.com/statisticsnorway/statbus/refs/heads/master/install.sh
```

The redirect always points at `master`, so the served script is whatever
is committed to master at the moment the operator runs `curl`.

### Channels

`install.sh` resolves a version via one of three channels, selected by
`--channel <name>` (default: `stable`). Channels are the organizing
principle: there is no moving git tag mediating the resolver. Each
channel has a well-defined, independent resolver path.

| Channel      | Resolver                                              | Binary source           |
|--------------|-------------------------------------------------------|-------------------------|
| `stable`     | GitHub `/releases/latest` (excludes prereleases)      | Release artifact        |
| `prerelease` | Newest `v*-rc.*` via `/releases?per_page=50`          | Release artifact        |


Explicit override:

- **`--version vX.Y.Z`** — skip channel resolution and install the
  exact tag. Useful for rollbacks or repeated deterministic installs.

Rationale for the shape:

- **No moving tags.** The `install-verified` tag approach (rc.41-rc.61)
  coupled CI pipeline outcomes to install-time resolver logic, and
  needed `--force` on every consumer's `git fetch` to handle the tag
  being moved. Deleted in rc.62. Channels replace it: each one resolves
  independently from real release metadata, nothing forces tags over.
- **No `--force` anywhere in the installer toolchain.** Silent
  failures previously hid rune's rc.59/rc.60 root causes. Every
  `git fetch --tags` in `install.sh`, `cloud.sh`, and
  `cli/internal/upgrade/github.go` runs without `--force` so operators
  see the real error.
- **Stable is the default** so a bare `curl … | bash` with no flags
  gets the most conservative track.

Migration note (rc.62): `--prerelease` was renamed to
`--channel prerelease`. The old flag now prints an error message
pointing at the new form and exits 1. The unified `cloud.sh` fleet tool
was updated in the same commit, so operator workflows continue working.

### Updating install.sh

1. Edit `install.sh` in this repo.
2. Commit and push to master.
3. The change is live immediately because the redirect always points
   at `refs/heads/master`. Verify with
   `curl -fsSL https://statbus.org/install.sh | head -5`.

### Concurrency safety

`install.sh` eventually runs `./sb install`, which performs the upgrade-mutex check (see `doc/upgrade-timeline.md#flag-file-mutex-install--service`). If an orchestrated upgrade is in flight, the install aborts with a diagnostic message.

To update a live server without tripping the mutex, stop the upgrader first:

```bash
systemctl --user stop 'statbus-upgrader@*.service'
curl -fsSL https://statbus.org/install.sh | bash -s -- --channel prerelease
```

`./cloud.sh install <server>` does this automatically. Fresh installs on a brand-new server have no running service to conflict with.

See `doc/upgrade-timeline.md` for the full upgrade architecture.
