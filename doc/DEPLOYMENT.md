# StatBus Deployment Guide

## Removing an installation

As the service user, run `curl -fsSL https://statbus.org/uninstall.sh | bash`
(for a candidate install, `https://statbus.org/rc/uninstall.sh`), or run
`./sb uninstall` from `~/statbus`.
All entry points use the same standalone script. It lists every selected
Docker resource, unit file, and checkout path before asking for `DELETE`.
Interactive removal asks `Keep the users? [Y/n]` and
`Keep the credentials? [Y/n]`, and, only when `~/statbus/dbdumps/` holds
database backups, `Keep the 1 database backup? [Y/n]` (with the count found).
All three are kept by default. A kept users file moves to
`~/statbus.users.yml`, a kept credentials file to `~/statbus.env.credentials`
(both mode `0600`), and kept database backups to `~/statbus.dbdumps/`; the
plan lists each move. The uninstaller refuses to overwrite a different file
already at a home path, before it stops or deletes anything. Because the kept
files leave the checkout, `~/statbus` itself is removed completely. The
upgrade snapshots in `~/statbus-upgrade-snapshots` (and a pre-rename
`~/statbus-backups`) are always removed: a snapshot can only roll back the
installation being removed. Non-interactive removal deletes
database backups, users and credentials and requires
`STATBUS_UNINSTALL_CONFIRM=yes-delete-everything`.

The next install moves `~/statbus.users.yml`, `~/statbus.env.credentials` and
`~/statbus.dbdumps/` back into the checkout, so the same administrator and the
same generated secrets are reused and no second copy is left in the home. When
it brings back database backups, the install ends by naming the newest one and
the command that restores it (`cd ~/statbus && ./sb db restore <file>`); it
never restores by itself. Do not edit the home copies while StatBus is
installed. A credentials file supplied through the installer's configuration is
still read as an input.

Details go to `~/statbus-uninstall.log`, including the plan and the answers
given. The service account needs Docker
access, not sudo, to remove container-owned checkout files. The uninstaller
tests its Docker cleanup helper before stopping services and only removes
image tags attributable to this project and unused by other containers. A
legacy system-wide upgrade unit still requires an administrator with sudo
access. Host accounts, firewall rules, and apt settings belong to host
provisioning and are not removed. After full removal, run the regular
`install.sh` command for a fresh installation.

**Deletion boundary.** Docker 25 or newer is required. All recursive deletion
of the checkout runs inside a Docker helper that sees your home directory
through a private, non-recursive bind, so a directory mounted anywhere under
`~/statbus` is never entered or deleted. The uninstaller refuses before
stopping anything if it finds such a mount, or if Docker is older or cannot
be checked. One narrow case remains, disclosed here: before the confirmation
the uninstaller creates its own marker file `~/statbus/tmp/upgrade-in-progress.json`
(and `~/statbus/tmp` if it is missing). An administrator with root who mounts
another directory of the same filesystem onto `~/statbus` or `~/statbus/tmp`
exactly between the uninstaller's checks and that write, and detaches it
again, can make that one marker file (and `tmp`) be created, written or removed
in the mounted directory instead. No other file outside `~/statbus` can be
affected, and nothing outside it is deleted recursively.

This guide is for **system administrators** deploying StatBus for a single country or organization.

**Note**: For multi-tenant cloud deployments (hosting multiple countries), see [CLOUD.md](CLOUD.md).

<img src="diagrams/infrastructure-standalone.svg" alt="Standalone Deployment Architecture" style="max-width:100%;">

## Table of Contents

- [Deployment Modes](#deployment-modes)
- [Single Instance Deployment](#single-instance-deployment)
  - [Health and monitoring](#health-and-monitoring) (full guide: [monitoring.md](monitoring.md))
  - [Database backup and restore](#database-backup-and-restore)
- [Configuration](#configuration)
- [PostgreSQL Access Architecture](#postgresql-access-architecture)
- [Custom TLS Certificates](#custom-tls-certificates)
  - [Troubleshooting Custom Certificates](#troubleshooting-custom-certificates)
- [Automatic Upgrades](#automatic-upgrades)
- Security: see [SECURITY.md](SECURITY.md)

---

## Deployment Modes

StatBus supports three deployment modes, controlled by the `CADDY_DEPLOYMENT_MODE` environment variable:

### 1. Development Mode

**Purpose**: Local development with hot-reload

**Characteristics**:
- HTTP on the slot's HTTP port, and HTTPS with a self-signed internal CA on the slot's HTTPS port
- PostgreSQL accessible on custom port (default: 3024)
- Domain: `local.statbus.org` (resolves to 127.0.0.1)
- Next.js runs separately on host machine (`pnpm run dev`)

**Use case**: Developers working on StatBus source code

#### Ports (slot offset 1, the usual local layout)

The web entry point serves **plain HTTP and TLS on two different ports**. Sending
TLS to the HTTP port produces the browser error `SSL_ERROR_RX_RECORD_TOO_LONG`,
because the server answers in plaintext.

| Port | Service | Notes |
| :--- | :--- | :--- |
| 3010 | Caddy proxy, **HTTP** | Use `http://local.statbus.org:3010` |
| 3011 | Caddy proxy, **HTTPS** | Use `https://local.statbus.org:3011`; self-signed internal CA, so the browser warns |
| 3012 | Next.js app directly | Bypasses the proxy |
| 3013 | PostgREST (`/rest`) | The API the browser calls |
| 3014 | PostgreSQL, plaintext | Convenient for local tooling |
| 3015 | PostgreSQL, TLS + SNI | Production-like connections |
| 3016 | PostgREST admin server | Loopback only, internal readiness signal |

Each deployment slot adds 10 to 3000 for its own set of ports, so slot offset 2
uses 3020-3026 and so on.

### 2. Standalone Mode

**Purpose**: Single-server production deployment

**Characteristics**:
- Handles HTTPS directly with automatic ACME/Let's Encrypt certificates
- Supports custom certificates (for organizations with their own CA)
- PostgreSQL accessible on standard port 5432 with TLS+SNI
- All services run in Docker
- Direct public access without additional proxy

**Use case**: National statistical office deploying for one country

**Requirements**:
- Public domain name (e.g., `statbus.example.com`)
- DNS A record pointing to server IP
- Open ports: 80 (HTTP), 443 (HTTPS), 5432 (PostgreSQL)

### 3. Private Mode

**Purpose**: Behind host-level reverse proxy

**Characteristics**:
- HTTP only (HTTPS handled by host proxy)
- Trusts X-Forwarded-* headers from proxy
- PostgreSQL forwarding from host proxy to Docker network
- Multiple instances can run on same host (different ports)

**Use case**: Part of multi-tenant cloud deployment

---

## Single Instance Deployment

This section covers deploying StatBus for a single country or organization.

### Prerequisites

**Server Requirements**:
- **OS**: Linux (Ubuntu 26.04 LTS is the primary tested OS; Ubuntu 24.04 LTS remains supported)
- **CPU**: 4 cores minimum
- **RAM**: 16 GB minimum
- **Disk**: 20 GB free minimum on both Docker storage and the backup filesystem; 40 GB free recommended for getting started. Plan more capacity as data grows.
- **Network**: Public IP address with open ports 80, 443, 5432

**Database memory** is sized from the host, not fixed. Every
`./sb config generate` (and therefore every `./sb install`, whose Settings
step runs it) measures the memory available to Docker
(`docker info --format '{{.MemTotal}}'`) and derives `DB_MEM_LIMIT`:
standalone allocates the total minus max(2 GiB, 25%) for the OS and other
containers; private slots allocate min(8 GiB, 50%); development slots allocate
min(4 GiB, 25%), so development can run deliberately small. The result is a
whole number of GiB, rounded down, with a floor of 1G. The run prints one
line, for example `DB memory: detected 16 GiB, mode standalone, allocated 12G`.
Re-running after a resize picks up the new size. If the measurement fails,
the installer uses 4G and says so.

To pin the value instead, set `DB_MEM_LIMIT` in `.env.config`; it is kept and
the installer reports it as an operator override. One legacy form is treated
as derived rather than as an operator statement: the exact line
`DB_MEM_LIMIT=4G` that older versions wrote automatically is removed and
re-derived. To pin 4G on purpose, mark the line, for example
`DB_MEM_LIMIT=4G # pinned`.

**Software Requirements**:
- Docker 24.0+
- Docker Compose 2.20+
- Git

#### Installing Prerequisites on Ubuntu

**Install Git**:
```bash
sudo apt update
sudo apt install -y git
```

**Install Docker and Docker Compose**:

Add Docker's official GPG key:
```bash
sudo apt install -y ca-certificates curl gnupg
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg
```

Add Docker repository:
```bash
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list
```

Install Docker:
```bash
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

Add your user to docker group (to run docker without sudo):
```bash
sudo usermod -aG docker $USER
newgrp docker
```

**Important Docker Security Note**:
Docker Compose bypasses UFW firewall rules. Ensure you carefully review which ports are exposed in docker-compose.yml files. StatBus minimizes exposure by binding sensitive ports to localhost only in private mode.

### Server Setup (Required)

Before installing StatBus, run the setup script to harden the OS and create
the accounts StatBus expects. Ubuntu 24.04 LTS and Ubuntu 26.04 LTS are
supported. This is step 1 of a two-phase install:

```bash
sudo -i   # root login shell: HOME=/root, clean environment
curl -fsSL https://statbus.org/setup.sh | bash
```

That is the latest stable release's setup; [setup-ubuntu-lts.md](setup-ubuntu-lts.md)
shows the forms for the newest candidate and for a specific release.

The script configures:
- HTTPS APT sources (optional, for networks that block HTTP)
- SSH key-only authentication (no passwords)
- Automatic nightly updates, Docker included (containers restart at night)
- CrowdSec intrusion detection and UFW firewall (optional for private networks)
- Docker CE + Compose plugin
- `devops` user (ops/admin) with passwordless sudo, docker group, and GitHub
  SSH keys
- **`statbus` service account** (`service-account` stage) — this is the user StatBus itself
  will be installed under and operated as. SSH keys from the same GitHub
  users; Docker group membership and systemd `--user` linger come from the
  `core-tools` stage, linger after Docker access so the upgrader has it

**Servers prepared before v2026.11.1: turn on nightly Docker updates.** The
nightly automatic updates used to install only Ubuntu's own packages, so
Docker (from Docker's own package source) was never updated unless someone
did it by hand. Setup from v2026.11.1 on includes Docker; a server prepared
earlier keeps the old setting until its auto-updates stage is rerun. Once,
as root in a root login shell, run:

```bash
sudo -i
curl -fsSL https://statbus.org/setup.sh | bash -s -- --only-stages auto-updates
```

Then check that Docker is included: `unattended-upgrade --dry-run -d 2>&1 | grep -i docker`
lists the Docker packages when an update is waiting. Docker updates restart
StatBus's containers; that happens in the night window (from 01:00), and every
StatBus service starts again by itself.

**For STATBUS deployments:**
- `https-sources` decides by probing: it changes nothing where HTTP is
  reachable, so it needs no skip.
- **Skip `security-tools`** (`--skip-stages security-tools`) only if your
  server is on a private network with existing firewall infrastructure.

See [setup-ubuntu-lts.md](setup-ubuntu-lts.md) for full details.
For Hetzner physical hosts booted in rescue mode, also see
[hetzner-bootstrap.md](hetzner-bootstrap.md).

### Quick Install

After setup finishes, **log in as the service account** (not as devops or
ubuntu) and run the StatBus installer:

```bash
ssh statbus@<your-host>
curl -fsSL https://statbus.org/install.sh | bash
```

statbus.org serves the latest stable release's own scripts. To test the
newest release candidate instead, use the `/rc/` shortcuts; each runs that
candidate's own script, and `install.sh` installs that candidate:

```bash
# as root (sudo -i):
curl -fsSL https://statbus.org/rc/setup.sh | bash
# as the service account:
curl -fsSL https://statbus.org/rc/install.sh | bash
curl -fsSL https://statbus.org/rc/uninstall.sh | bash
```

Every script is run the same way, piped from its URL, so it is always the
current release's; nothing is kept on disk to go stale. Piped, each script
reads its answers from your terminal, and a download cut short runs nothing.
Options go after `bash -s --`, for example `| bash -s -- --version v2026.11.0`.

To remove the installation later, run
`curl -fsSL https://statbus.org/uninstall.sh | bash` as the same service user. It removes
`~/statbus` (with its maintenance folder) and the upgrade snapshots in
`~/statbus-upgrade-snapshots`. It asks whether to keep the users and
credentials (moved to `~/statbus.users.yml` and `~/statbus.env.credentials`)
and, when there are any, the database backups (moved to `~/statbus.dbdumps/`).

This is an interactive install. Without a terminal, use the unattended form
below.

#### Unattended install

As the service account, create a file with **these deployment answers and explicit trust choice**, the same
questions asked by the interactive installer:

```dotenv
CADDY_DEPLOYMENT_MODE=standalone
SITE_DOMAIN=statbus.ssb.no
DEPLOYMENT_SLOT_NAME=Norway
DEPLOYMENT_SLOT_CODE=no
TRUST_GITHUB_USER=jhf
```

| Key | Interactive prompt |
|---|---|
| `CADDY_DEPLOYMENT_MODE` | Deployment mode (development/standalone/private) |
| `SITE_DOMAIN` | Domain name |
| `DEPLOYMENT_SLOT_NAME` | Country name |
| `DEPLOYMENT_SLOT_CODE` | Country code |
| `TLS_CERT_FILE` | TLS certificate fullchain file (custom certificate) |
| `TLS_KEY_FILE` | TLS certificate private key file (custom certificate) |
| `TRUST_GITHUB_USER` | Release signer to trust (GitHub username). Releases are signed; this names the GitHub user whose published signing key the installer verifies release tags against; jhf is the SSB release signer. |

A standalone or private installation serves one country: `DEPLOYMENT_SLOT_NAME` is the
country name shown in the web interface and `DEPLOYMENT_SLOT_CODE` is its lowercase
country code (ISO 3166, for example `no`), used in container names and the subdomain.
The interactive installer suggests the country from the domain (`no.statbus.org`,
`statbus.ssb.no`) or this computer's time zone, and the code from the country. A code
that is not that country's code is accepted with a warning, so a deliberate test
installation can proceed. The code must always be lowercase letters and digits,
starting with a letter, at most 20 characters. A `development` installation asks
the same keys as "Display name" and "Deployment code (short, lowercase)" and may
invent them (defaults `StatBus` and `local`).

After the last question the installer shows every answer and asks
`Use these answers? [Y/n]`. Enter or `y` accepts; `n` asks all the questions again
with the previous answers as the defaults, so a mistyped answer is corrected by
typing only that answer and pressing Enter at the rest. Nothing is written to
`.env.config` before acceptance. The review exists only in interactive mode; an
answers file (`STATBUS_ENV_CONFIG`) is validated as before.

`TLS_CERT_FILE` and `TLS_KEY_FILE` are optional and must be given together; they select the custom-certificate path (see Custom TLS Certificates below) and are never asked interactively.

Keep this input outside `~/statbus`, which the installer clones itself. Protect
it with mode `0600` and explicitly export its path before running the installer:

```bash
chmod 0600 "$HOME/install-input.env"
export STATBUS_ENV_CONFIG="$HOME/install-input.env"
# Optional: explicitly provide your existing user definitions for first install.
# (Without it, a users file at ~/statbus.users.yml is found and used.)
export STATBUS_USERS_FILE="$HOME/initial-users.yml"
# Optional: choose a release instead of latest stable.
export STATBUS_INSTALL_VERSION='<release-tag>'
curl -fsSL https://statbus.org/install.sh | bash -s -- --non-interactive
```

For a candidate, set `STATBUS_INSTALL_VERSION=<candidate-tag>` (or use the
compatible `--version <candidate-tag>` flag) and use that candidate's `install.sh`
file if the hosted script does not yet carry this feature. Different explicit
version answers refuse before downloads; matching values are accepted. Relative
paths resolve from the invoking directory, before the script changes directory.
The answers file is never searched for; its path is always given explicitly.
The users file is the one exception, see "How the installer provisions users"
below. The shell passes these paths through;
`./sb install` validates and imports them, so direct CLI installs have the same
contract. A missing key names both the key and its prompt. Extra keys, duplicate
keys, empty values and malformed declarations are refused. With no input path,
a fresh `--non-interactive` install prints a complete recipe with the input keys,
recommended signer, environment variables and rerun instruction.

`TRUST_GITHUB_USER=jhf` is explicit consent to trust the recommended signer
(Jorgen H. Fjeld, https://github.com/jhf), not an automatic consequence of
non-interactive mode. Releases are signed; this names the GitHub user whose
published signing key the installer verifies release tags against; jhf is the SSB
release signer. The installer fetches and persists the actual signing key through
the existing trust step, never copies this input username into runtime
`.env.config`. Interactive installation asks at that step and displays key
fingerprints. The legacy `--trust-github-user` flag may supply the answer instead;
if both file and flag provide it, they must agree. No separate trust environment
variable is required. Version selection remains a bootstrap input, not a file key.

`DEPLOYMENT_SLOT_PORT_OFFSET=1` is a fixed installer output, **not an input key**.
Other tuning such as REST URLs, debug flags or a nondefault upgrade channel is
applied **after** the first installation, just as with interactive installation:

```bash
cd "$HOME/statbus"
./sb dotenv -f .env.config set UPGRADE_CHANNEL prerelease
./sb config generate
./sb restart all
```

`sb restart all` (also `all_except_app`) safely stops an active upgrader,
waits for the application stack to be healthy, then starts the daemon with the new settings.
The upgrade mutex remains held until the daemon reports database connection and
LISTEN readiness. A failed or interrupted restart retains an explicit restart
barrier. Fix the reported cause and retry the same `sb restart <profile>` command.
`sb install` refuses that barrier before probing the database, and no operator
`systemctl` command is needed.
An upgrade/install marker causes refusal before any service disruption, including
stale recovery markers: finish the operation or use `sb install` to recover.
An intentionally inactive daemon stays inactive. `sb restart app` remains narrow.
No systemd lifecycle command is required from the operator.

Only first-time configuration creation requires the input file. Existing
configuration belongs to the box: repair, rescue and internal upgrade fixups
neither demand this file nor re-import it. Inputs are retained, so protect or
remove credential-bearing files after installation. This seam first ships after
v2026.09.0. The default upgrade channel is derived from the chosen deployment
mode, not from the presence of unattended inputs.

For a specific version (e.g. a release candidate, or downgrading):
```bash
ssh statbus@<your-host>
curl -fsSL https://statbus.org/install.sh | bash -s -- --version v2026.03.0-rc.25
```

`install.sh` always installs into `${HOME}/statbus/` of the invoking user;
that's why it must be run as `statbus` specifically. Running as `devops` or
the default cloud-image user places the install in the wrong home.

The installer:
- Detects your OS and architecture
- Downloads the `sb` CLI binary from the latest GitHub release
- Runs `./sb install` which bootstraps the full environment (Docker images, configuration, database)

After installation, follow the on-screen instructions to configure and start STATBUS.

> **If the server already has an upgrader running**, stop it before re-invoking the installer, or use `./cloud.sh install <server>` which handles this automatically. `./sb install` refuses to proceed if an orchestrated upgrade is in flight (see [upgrade-timeline.md](upgrade-timeline.md#flag-file-mutex-install--service)).
> ```bash
> systemctl --user stop 'statbus-upgrader@*.service'
> curl -fsSL https://statbus.org/install.sh | bash -s -- --channel prerelease
> ```

### Manual Installation Steps

If you prefer manual installation, follow these steps:

#### 1. Clone Repository

```bash
# On your server
git clone https://github.com/statisticsnorway/statbus.git
cd statbus
```

#### 2. Configure Git Hooks

```bash
git config core.hooksPath .githooks
```

#### 3. Create the first administrator during installation

Run `./sb install` as the application user. If no users file is present, it
asks for the first administrator's email and name, then reads and confirms the
password without echoing it. Do not put a plaintext password in the deployment
guide or a shell command. For automated installation only, supply an explicit
`STATBUS_USERS_FILE` path to a protected answers file.

##### How the installer provisions users

The installer never finishes silently with a users file unused, and never asks
for a user it already has. It uses the first of these that applies, and says
which one in its output:

1. `STATBUS_USERS_FILE`, when set. A missing, unreadable or empty file is an
   error naming the path; the installer does not fall back to asking.
2. A users file you placed before installing: `~/statbus.users.yml` (the
   operator-home input file, mode `0600`) or `~/statbus/.users.yml`. The
   installer prints `Found <path> with N users; using it.` If both exist and
   list different users, the installer refuses until you keep one. When
   `STATBUS_USERS_FILE` is also set it wins, and the installer names the home
   file it did not use.
3. Otherwise, in a terminal, it asks for the first administrator, prints
   `Created administrator <email>.` and saves that entry to
   `~/statbus/.users.yml` (mode `0600`, never printed), so a later install
   reuses it instead of asking again. A reinstall after a keep-uninstall moves
   the kept `~/statbus.users.yml` back into the checkout.

An unattended run (`--non-interactive`, or no terminal) with none of these
stops before changing anything and names both remedies. Every install ends
with `User accounts: N`; if nobody can sign in, or a supplied file lists users
that do not exist, it prints a `⚠ USERS:` warning with the fix: place the file
at `~/statbus/.users.yml`, then run `cd ~/statbus && ./sb users create`.

#### 4. Generate Configuration

```bash
./sb config generate
```

This creates:
- `.env` - Main environment file (generated, do not edit directly)
- `.env.credentials` - Secure credentials (generated once, keep secret)
- `.env.config` - Deployment configuration (edit this for your setup)

#### 6. Edit Deployment Configuration

```bash
nano .env.config
```

**Key settings for standalone deployment**:

```bash
# Deployment identification
DEPLOYMENT_SLOT_NAME="Norway"  # The country this installation serves
DEPLOYMENT_SLOT_CODE="no"      # Its lowercase country code (ISO 3166)

# Deployment mode
CADDY_DEPLOYMENT_MODE=standalone

# Your public domain
SITE_DOMAIN=statbus.example.com

# Network addresses and ports are computed from deployment mode and slot.
```

After editing, regenerate:
```bash
./sb config generate
```

#### 5. Start Services

```bash
# Start all Docker containers
./sb start all

# Initialize database (first time only)
./sb migrate up
./sb users create
```

#### 6. Verify Deployment

```bash
# Check all services are running
./sb ps

# Check Caddy logs
./sb logs proxy

# Check database connectivity
./sb psql -c "SELECT version();"
```

#### 7. Access Your Instance

- **Web Interface**: https://statbus.example.com
- **API**: https://statbus.example.com/rest/
- **PostgreSQL**: statbus.example.com:5432 (with TLS)

### Ongoing Management

**Start/Stop Services**:
```bash
./sb stop all
./sb start all
```

**View Logs**:
```bash
./sb logs proxy   # Caddy logs
./sb logs db      # PostgreSQL logs
./sb logs app     # Next.js logs
./sb logs rest    # PostgREST logs
```

### Health and monitoring

The full guide is [monitoring.md](monitoring.md): what each check means, what a warning asks of you, and how to connect Nagios, Icinga, Zabbix or Uptime Kuma. In short:

`./sb monitor` reports one health reading for the
box (services, API, site and certificate, disk, backups, upgrader, worker
tasks). Run `./sb monitor` for the full explanation, `./sb monitor status` for
the upgrader's cached reading (refreshed every 60 seconds), or `./sb monitor
status --live` to measure now. The text output is already a Nagios/Icinga
plugin, and the exit code is 0 ok, 1 warning or upgrading, 2 critical, 3
unknown. `./sb monitor template zabbix` prints a Zabbix 7 template with the
agent `UserParameter` in its header; `./sb monitor template uptime` prints the
public `https://<SITE_DOMAIN>/monitor` URL and the statuses Uptime Kuma,
UptimeRobot and similar monitors should expect (200 for ok, warning or
upgrading; 503 for critical or unknown). `/monitor` stays reachable during
maintenance.

### Database backup and restore

StatBus keeps two kinds of database copy, each named for what it is
(STATBUS-574):

- A **backup** is a portable `pg_dump` file in `~/statbus/dbdumps/`. The
  upgrader writes one every `BACKUP_INTERVAL`, you can take one at any time,
  an uninstall can keep them, and `./sb db restore` loads one into any
  installation.
- An **upgrade snapshot** is a raw copy of the database volume, taken by the
  upgrader before each upgrade so it can roll back; the upgrader keeps it in
  `~/statbus-upgrade-snapshots/`. It only fits the installation it came from.
  Boxes installed before the rename kept these in `~/statbus-backups`; the
  install and the upgrader move that folder once no upgrade is in progress.
  Snapshot archives you take yourself with `./sb db snapshot create` stay
  with the installation: `~/statbus/dbdumps/<slot>_<timestamp>.snapshot.tar.gz`
  (STATBUS-590). `list`, `restore` and `purge` act only on this slot's archives.

```bash
./sb db backup create           # Backup to dbdumps/ (manual, on-demand)
./sb db backup list             # List available backups
./sb db backup purge <N>        # Keep newest N backups per source, delete the rest
./sb db restore <file>          # Restore from a backup
./sb db snapshot list           # This slot's snapshot archives in dbdumps/
./sb db snapshot create         # Archive the database volume (stops db briefly)
./sb db snapshot restore <name> # Put a snapshot archive back into this installation
```

**Upgrade logs travel with the backup** (STATBUS-456): `./sb db backup create` and
`./sb db download <code>` also write a companion archive
`dbdumps/<stem>.logs.tar.zst` (gzip when the `zstd` binary is unavailable)
beside the `.pg_dump`. It carries `maintenance/logs/` and any `tmp/upgrade-logs/` of
an earlier release (minus the `latest` symlink) plus only the `tmp/install-logs/`
files the dumped database actually references, so a restored copy can show the logs its `public.upgrade` rows
point at. `./sb db restore <file>` unpacks the companion into `tmp/`,
merging with what is already on disk; when no companion exists the restore
still succeeds and prints that logs were not included. `db backup list` shows
whether a backup carries its logs, and `db backup purge` deletes dump and
companion as one unit. The companion contains log content from the source
box — treat it as exactly as sensitive as the dump itself.
`./sb db restore <file> --to <code>` (remote restore) does not upload the
companion.

**Built-in scheduled backup** (standalone): the always-on upgrader takes a
regular logical backup automatically — no cron, systemd timer, or external
scheduler to install (it is part of the service you already run). On standalone
installs this **is** the database backup, so it is enabled by default.

- **What it does**: on the configured cadence it runs `pg_dump -Fc` into
  `dbdumps/` (atomically — a partial/interrupted dump never overwrites a good
  one), then prunes the directory to the retention count.
- **When it runs**: every `BACKUP_INTERVAL`, plus a catch-up at service start if
  the last dump is older than the interval (so a backup missed while the box was
  off runs as soon as it comes back).
- **Coordination**: it automatically **skips** while an upgrade is in progress
  (the upgrade takes its own snapshot) and never runs two backups at once; a
  backup failure is logged (and sent to `UPGRADE_CALLBACK` if configured) but
  never crashes the service.
- **Where dumps land**: `dbdumps/<slot>_<timestamp>.pg_dump` in the instance
  directory. Restore any of them with `./sb db restore <file>`.

Tune or disable it in `.env.config` (then `./sb config generate`):

| Setting | Default | Meaning |
|---|---|---|
| `BACKUP_ENABLED` | `true` | Set `false` to opt out (e.g. a box with its own infra-level snapshots). |
| `BACKUP_INTERVAL` | `24h` | Cadence (Go duration, e.g. `12h`, `48h`). |
| `BACKUP_RETENTION_COUNT` | `7` | Dumps kept per source prefix; older ones are pruned. |

> Note: the scheduled backup pauses while the service is stopped. If you take the
> service down for an extended period, run `./sb db backup create` manually; the next
> service start also catches up an overdue backup.

**Apply Migrations**:
```bash
./sb migrate up
```

**Update StatBus**:

Updates are performed by the upgrader — the long-running program systemd runs
on the box. It is managed through its own commands:

```bash
./sb upgrader status                 # Unit state, and whether it runs the ./sb on disk
./sb upgrader stop                   # Stop it (under the upgrade lock; waits for exit)
./sb upgrader start                  # Start it
./sb upgrader install                # Write + enable its systemd unit
```

To upgrade, use the web interface: the footer's **Upgrade** button opens `/admin/upgrades`, and if an upgrade fails, run `./sb install` again to recover (see [How to upgrade](upgrades.md#how-to-upgrade)). From the command line:
```bash
./sb upgrade check                   # Fetch new releases and register them as candidates
./sb upgrade register v2026.03.1     # Record the target as a candidate (prepares it)
./sb upgrade schedule v2026.03.1     # Queue it to run (fires NOTIFY; requires the upgrader running)
./sb install                         # Alternative: dispatch any scheduled row inline,
                                     # without waiting for the upgrader's tick
```

`./sb install` is the unified entrypoint — safe to run on a healthy install (acts as an idempotent config refresh), and it routes to inline upgrade when a scheduled row is pending. See `doc/upgrade-timeline.md` for the full dispatch ladder.

### Statistical unit export (search page and unit history)

Both export formats (CSV and Excel) use ONE server mechanism, the app route
`GET /api/search/export` (STATBUS-421):

- **How it runs.** The app opens a dedicated connection as `authenticator`
  (`POSTGRES_AUTHENTICATOR_PASSWORD`, already in the app container's
  environment), starts a `READ ONLY REPEATABLE READ` transaction, switches to
  the user's own role with `auth.jwt_switch_role(<statbus cookie>)` (so Row
  Level Security applies exactly as on `/rest`), counts the rows, and streams
  `COPY (SELECT ...) TO STDOUT WITH (FORMAT CSV, HEADER)`. The count and the
  COPY share one snapshot; the count is sent as `X-Export-Total-Rows`.
- **Resources.** Memory is constant on the database and the app (COPY
  streams with backpressure to the browser); there is no response-size
  ceiling. A long export holds one database connection for its duration, and
  runs under an export-specific `statement_timeout` of 30 minutes (a slow
  client's backpressure legitimately keeps the statement open). Measured on
  the Norway dump: 1,976,463 rows, 415 MB, about 22 s.
- **Completeness.** The browser counts the CSV records it receives and keeps
  the file only when they equal `X-Export-Total-Rows`; any shortfall, network
  failure or server abort discards the file and shows rows received against
  expected. The server logs every mid-stream failure (`Search export failed
  mid-stream`, with URL, rows sent, expected rows, bytes, elapsed time); the
  browser reports its own failures through `/api/logger`.
- **Excel.** The browser converts the same CSV stream into a workbook while
  it arrives, in a Web Worker, so there is no waiting after the download.
  One sheet holds 1,048,576 rows including the header, so Excel is refused
  above **1,048,575 data rows** (the route answers 413 for `max_rows`), with
  a message pointing to CSV.
- **Where the file goes.** Browsers with `showSaveFilePicker` (Chromium,
  Edge; requires HTTPS) write straight to the chosen file with flat memory.
  Browsers without it (Firefox) stream into the Origin Private File System
  (OPFS, disk-backed, flat memory) and hand the finished file to a normal
  download; the browser then copies it to Downloads, a one-off cost after
  completion measured at 7.7 s for a 117 MB workbook in Firefox 142 (3.6 s at
  500k rows), during which the UI says "Saving file…". The OPFS entry is
  removed a minute after the hand-off, or at once if the export fails. Only
  where neither exists (plain HTTP, which is not a secure context in any
  browser, and some private windows) is the file collected in memory, which
  costs memory equal to the file (about 415 MB for a full Norway CSV, about
  113 MB for an Excel file at the sheet limit). Serve StatBus over HTTPS.
- **Proxy.** The response is a long-lived streamed download
  (`X-Accel-Buffering: no`, `Cache-Control: no-store`); a reverse proxy in
  front of StatBus must not buffer it or cut it with a short read timeout.

---

## Configuration

### Environment Variables

StatBus uses a layered configuration approach:

```
.env.credentials (generated once, contains secrets)
       +
.env.config (edit this for deployment settings)
       ↓
   generate-config
       ↓
     .env (generated, used by Docker Compose)
```

**Key Configuration Files**:

| File | Purpose | Edit? |
|------|---------|-------|
| `.env.config` | Deployment settings | ✅ Yes |
| `.env.credentials` | Secure credentials | ❌ No (generated once) |
| `.env` | Generated environment | ❌ No (regenerated) |
| `.users.yml` | Initial user accounts | ✅ Yes |

### Important Environment Variables

**Deployment Identity**:
- `DEPLOYMENT_SLOT_NAME`: Human-readable name
- `DEPLOYMENT_SLOT_CODE`: Short code for URLs and container names

**Network Configuration**:
- `CADDY_HTTP_BIND_ADDRESS`: IP for HTTP (default: `0.0.0.0`)
- `CADDY_HTTPS_BIND_ADDRESS`: IP for HTTPS (default: `0.0.0.0`)
- `CADDY_DB_BIND_ADDRESS` and `CADDY_DB_PORT`: generated from deployment mode and slot, not operator inputs

**Deployment Mode**:
- `CADDY_DEPLOYMENT_MODE`: `development` | `standalone` | `private`

**Domain**:
- `SITE_DOMAIN`: Your public domain (required for standalone and private modes)

**Docker Build** (for HTTPS-only networks):
- `APT_USE_HTTPS_ONLY`: Set to `true` if your network blocks HTTP traffic. This switches Docker image builds to use HTTPS mirrors for apt packages. Default: `false`

> **Note**: The install script (`statbus.org/install.sh`) automatically detects your platform. For HTTP-blocked networks, enable this setting manually.

### Docker Compose Profiles

Control which services start:

```bash
# All services (default)
./sb start all

# Backend only (no Next.js app)
./sb start all_except_app
```

---

## PostgreSQL Access Architecture

### Standalone Mode Architecture

```
Client (psql, app)
    ↓ TLS connection to statbus.example.com:5432
    ↓ with SNI = statbus.example.com
    ↓ and ALPN = postgresql
    ↓
Caddy (Layer4 TLS proxy)
    ↓ Terminates TLS using ACME certificate
    ↓ Matches SNI + ALPN
    ↓ Forwards plain TCP to db:5432 (Docker network)
    ↓
PostgreSQL container
    ✓ Receives plain TCP connection
```

**Benefits**:
- TLS encryption for all PostgreSQL connections
- PostgreSQL doesn't need TLS configuration
- Standard port 5432
- Automatic certificate management via Let's Encrypt

### Connection Details

Users connect with:
```bash
export PGHOST=statbus.example.com
export PGPORT=5432
export PGDATABASE=statbus
export PGUSER=username
export PGPASSWORD=password
export PGSSLNEGOTIATION=direct
export PGSSLMODE=verify-full
export PGSSLSNI=1
psql
```

See [Integration Guide](INTEGRATE.md#postgresql-direct-access-level-3) for detailed connection examples.

---

## Custom TLS Certificates

By default, standalone mode uses automatic ACME certificates from Let's Encrypt. If your organization requires using its own certificates (e.g., from an internal CA or a specific certificate provider), you can configure StatBus to use custom certificates instead.

### Recommended: `./sb cert install`

Use the certificate CLI, not manual `mkdir`/`cp`/`.env.config` edits. It validates the certificate/key pair, shows you the cert details before writing anything, places the files, updates `.env.config`, regenerates Caddy's configuration, restarts the proxy, and probes `https://SITE_DOMAIN` to confirm Caddy is actually serving the new certificate:

```bash
cd ~/statbus

# PFX / PKCS#12 (single file, password-protected) — common CA export format
./sb cert install ~/Downloads/your-cert.pfx

# Separate PEM files — fullchain certificate + private key
./sb cert install ~/fullchain.pem ~/privkey.pem
```

`./sb cert install` also repairs the operational snag that trips up existing boxes: once the proxy container has started at least once, Docker owns `caddy/data/` as `root:root`, so a normal user cannot write under it directly — whether `custom-certs/` was never created, or already exists (e.g. from an earlier manual `sudo mkdir`) but is still not writable. `./sb cert install` probes real writability and repairs `caddy/data/custom-certs/` itself (via a throwaway container, the same mechanism the installer uses to repair root-owned backup directories) — no `sudo` required, and Caddy's own certificate state under `caddy/data/caddy/` is left untouched.

Other useful subcommands:

```bash
./sb cert show      # inspect the certificate Caddy is currently serving
./sb cert remove     # revert to automatic Let's Encrypt (ACME) issuance
```

Run `./sb cert install --help` for the full detection rules (PFX vs PEM, content-based not extension-based) and `./sb cert show --help` / `./sb cert remove --help` for their details.

### Installing the certificate up front (fresh installs)

A fresh standalone install can be born serving your certificate instead of installing first and running `./sb cert install` afterwards. The installer runs the SAME code path as `./sb cert install` — same PFX/PEM detection, password handling, file placement under `caddy/data/custom-certs/`, and the same `TLS_CERT_FILE`/`TLS_KEY_FILE` write into `.env.config` — before Caddy is ever started.

Unattended installs take environment variables (forwarded by `install.sh` exactly like `STATBUS_ENV_CONFIG`; relative paths resolve against your working directory):

```bash
# PEM pair (fullchain + private key)
export STATBUS_TLS_CERT_FILE=/path/to/fullchain.pem
export STATBUS_TLS_KEY_FILE=/path/to/privkey.pem

# OR one PFX/PKCS#12 file, with its password
export STATBUS_TLS_PFX_FILE=/path/to/your-cert.pfx
export STATBUS_TLS_PFX_PASSWORD='the-password-your-CA-sent'

curl -fsSL https://statbus.org/install.sh | bash
```

Without `STATBUS_TLS_PFX_PASSWORD`, a PFX password is prompted on a terminal, exactly as `./sb cert install` prompts. Interactive fresh installs in standalone mode are also asked once whether they have a certificate to install; answering no keeps automatic Let's Encrypt. Certificate input is refused in private mode (the upstream proxy owns the certificate) and development mode (Caddy uses its internal CA).

The rest of this section documents the on-disk layout and the manual steps `./sb cert install` performs, for reference and troubleshooting — you should not need to run them by hand.

### Certificate Requirements

Your certificate files must be:
- **PEM format** (base64 encoded)
- **Fullchain format** for the certificate file (server certificate + intermediate CA certificates concatenated)
- **Unencrypted** private key (no password protection)

### Directory Structure

Caddy's data directory is mounted at `caddy/data/`:

```
caddy/data/
├── caddy/              # Caddy-managed (ACME certs, internal PKI)
│   ├── certificates/   # Auto-obtained certificates
│   └── pki/            # Internal CA for development mode
└── custom-certs/       # Your custom certificates go here
```

The `caddy/data/` directory is gitignored to protect sensitive private keys.

### Manual Setup (reference — prefer `./sb cert install` above)

#### 1. Prepare Certificate Files

**Option A: Converting from PFX/PKCS#12 format**

If your provider supplies a `.pfx` or `.p12` file, extract the certificate and key with OpenSSL into protected files, then configure the certificate paths as described below. Do not commit private keys.

**Option B: From separate PEM files**

If you received separate certificate and CA chain files, concatenate them into fullchain format:

```bash
# Concatenate server cert + intermediate CA(s) + root CA (if provided)
cat server.crt intermediate.crt > caddy/data/custom-certs/domain.crt

# Or if you have a separate CA bundle file:
cat server.crt ca-bundle.crt > caddy/data/custom-certs/domain.crt

# Copy the private key
cp server.key caddy/data/custom-certs/domain.key

# Set secure permissions
chmod 600 caddy/data/custom-certs/domain.key
```

The fullchain order should be:
1. Server certificate (your domain)
2. Intermediate CA certificate(s)
3. Root CA certificate (optional, usually not needed)

#### 2. Configure Environment

Edit `.env.config` and set the certificate paths:

```bash
# Custom TLS certificate paths (inside container)
TLS_CERT_FILE=/data/custom-certs/domain.crt
TLS_KEY_FILE=/data/custom-certs/domain.key
```

#### 3. Regenerate Configuration

```bash
./sb config generate
```

This updates the Caddy configuration to use your custom certificates instead of ACME.

#### 4. Restart Caddy

```bash
docker compose restart proxy
```

#### 5. Verify Certificate

**HTTPS (web interface and API)**:
```bash
# Check certificate details
openssl s_client -connect your-domain.com:443 -servername your-domain.com < /dev/null 2>/dev/null | openssl x509 -noout -text | head -20

# Or use curl
curl -vI https://your-domain.com 2>&1 | grep -A5 "Server certificate"
```

**PostgreSQL TLS (port 5432)**:

For low-level inspection of the PostgreSQL TLS connection (useful for debugging SNI/ALPN issues):
```bash
openssl s_client -connect your-domain.com:5432 \
  -servername your-domain.com \
  -alpn postgresql \
  -showcerts
```

This verifies:
- TLS certificate is valid and trusted
- SNI (Server Name Indication) is working
- ALPN negotiation for `postgresql` protocol succeeds

For functional verification, use psql:
```bash
PGSSLMODE=verify-full PGSSLNEGOTIATION=direct psql -h your-domain.com -p 5432 -U username -d statbus -c "SELECT 1"
```

### Switching Back to ACME

To return to automatic Let's Encrypt certificates, run:

```bash
cd ~/statbus
./sb cert remove
```

This archives the current certificate files to `caddy/data/custom-certs/archive/<timestamp>/` (not deleted — retrievable later), clears `TLS_CERT_FILE`/`TLS_KEY_FILE` in `.env.config`, regenerates Caddy's configuration, and restarts the proxy. Caddy then requests a fresh certificate from Let's Encrypt on the first HTTPS request, provided `SITE_DOMAIN` is publicly reachable on ports 80/443.

### Certificate Renewal

**Custom certificates**: You are responsible for renewing certificates before expiry. Renew by running `./sb cert install` again with the new files — it places them, updates `.env.config`, regenerates Caddy's configuration, restarts the proxy, and verifies the new certificate is being served:
```bash
cd ~/statbus
./sb cert install <full path to certificate> <full path to key>
```

**ACME certificates**: Caddy handles renewal automatically (no action needed).

### Inspecting Certificates

You can inspect both ACME-managed and custom certificates directly on the host:

```bash
# View ACME certificates (if using Let's Encrypt)
ls -la caddy/data/caddy/certificates/

# View custom certificates
ls -la caddy/data/custom-certs/

# Check certificate expiry
openssl x509 -in caddy/data/custom-certs/domain.crt -noout -enddate
```

### Troubleshooting Custom Certificates

**Certificate not loading**:
```bash
# Check Caddy logs for TLS errors
docker compose logs proxy | grep -i tls

# Verify certificate chain is valid
openssl verify -CAfile ca-bundle.crt caddy/data/custom-certs/domain.crt
```

**"certificate signed by unknown authority"**:
- Ensure the fullchain includes all intermediate certificates
- Verify the certificate order (server cert first, then intermediates)

**Permission denied**:
```bash
# Ensure files are readable by the container
chmod 644 caddy/data/custom-certs/domain.crt
chmod 600 caddy/data/custom-certs/domain.key
```

---

## Automatic Upgrades

StatBus includes an upgrader that automatically checks for new releases, downloads Docker images, and applies upgrades with backup and rollback support.

### Enabling the upgrader

`./sb install` installs, enables and starts the upgrader as the user-level systemd unit `statbus-upgrader@$USER.service`; `./sb upgrader install` writes and enables the unit on its own, and `./sb upgrader start|stop|status` manage it. The unit template is at `ops/statbus-upgrader.service`.

### Configuration

Configure upgrade behavior in `.env.config`, then run `./sb config generate`:

| Variable | Default | Description |
|----------|---------|-------------|
| `UPGRADE_CHANNEL` | *(unset)* | **An exception, not a requirement.** Leave it unset and the box follows the channel its `CADDY_DEPLOYMENT_MODE` derives: `standalone` → `stable`, `private` → `stable`, `development` → `local`. Set it only for a box that deliberately leads — e.g. `prerelease` on a box that should see release candidates before a statistical office does. A written value always wins over the derivation (STATBUS-307) |
| `UPGRADE_CHECK_INTERVAL` | `6h` | How often the service polls GitHub for new releases |
| `UPGRADE_AUTO_DOWNLOAD` | `true` | Pre-download Docker images when a new release is discovered |
| `UPGRADE_CALLBACK` | *(empty)* | Shell command run on install completion and on every upgrade start/success/failure/park event. See `ops/notify-slack.sh` for the reference implementation (Slack notifications). Always set this in `.env.config` — `.env` is regenerated by `sb config generate`, so a value set only there is wiped on the next install or upgrade. |

### Following an upgrade

**Admin UI**: the footer's **Upgrade** button opens `/admin/upgrades`, the official way to start and follow an upgrade. If one fails, run `./sb install` again to recover (see [How to upgrade](upgrades.md#how-to-upgrade)).

**CLI**:

```bash
./sb upgrade list
```

**Logs**: each upgrade has one log file, `maintenance/logs/<UTC time>-<id>-<version>-<16 random characters>.log`. The upgrade service and `./sb install` both add to it, and each run starts with its own header. `ls maintenance/logs` lists the logs in time order. Caddy serves them as plain files at `/logs/<name>`, so a log can be read while the database and app are down. The random part of the name keeps a log private: only someone given its link can find it. `/admin/upgrades` links each upgrade's log.

### Manual Trigger

```bash
./sb upgrade register v2026.03.1   # record the target as a candidate
./sb upgrade schedule v2026.03.1   # queue it to run
```

`schedule` promotes the registered candidate, which fires a `NOTIFY` to the running upgrader — it executes the upgrade with backup and rollback support.

### Targeting a specific version

To run a specific version as a one-off (instead of whatever the channel polls up), schedule it explicitly:

```bash
./sb upgrade schedule v2026.03.0   # queues the version; service picks it up on next tick
./sb install                       # or dispatch immediately without waiting for the service
```

Scheduled rows bypass channel filtering, so you can target any released version regardless of `UPGRADE_CHANNEL`.

### Reference

See [upgrades.md](upgrades.md) for the full upgrade system guide.

---
