# Upgrade System Guide

This guide covers operating the StatBus upgrader on a standalone or private-mode server. It explains how upgrades are discovered, scheduled, executed, and rolled back.

## How to upgrade

This is the official way to upgrade an installation; the rest of this guide explains what happens underneath.

1. **Upgrade from the web interface.** When a new version is available, the footer shows an **Upgrade** button beside the running version. It opens the upgrades page (`/admin/upgrades`), where **Upgrade Now** starts the upgrade after a confirmation. The page follows it to the end; users see a maintenance page for the minutes it runs.
2. **If an upgrade fails, run the installer again.** On the server, as the StatBus user, in the installation directory:

   ```bash
   ./sb install
   ```

   `./sb install` is the repair entrypoint: it reads the state the failed upgrade left, finishes or recovers it, and brings the installation back to a serving state. A failed upgrade has usually already rolled back by itself (see [Rollback](#rollback)); the installer is the one rescue to reach for when it has not, or when the page says the upgrade is waiting for a person.
3. **From the command line**, an operator without the web interface can do the same: `./sb upgrade schedule <version>` queues it, and `./sb install` runs it at once (see [CLI commands](#cli-commands)).

## Overview

The upgrader is a long-running process (`./sb upgrader`) that:

- Polls GitHub Releases for new StatBus versions
- Pre-downloads Docker images so upgrades start instantly
- Listens for operator commands via PostgreSQL LISTEN/NOTIFY
- Executes upgrades with an automatic pre-upgrade database snapshot, a read-only window over the destructive phase, and classify-then-act recovery (data-safe rollback where the box is behind target; a PARK that waits for a fix release where it is at target)
- Serves a maintenance page to users during the upgrade window
- Self-updates the `sb` binary after a successful upgrade

It is designed for remote servers where SSH access may be limited. Operators can trigger upgrades from the admin UI or the CLI, and the upgrader handles the rest.

## Architecture

```
  GitHub Releases API          Admin UI (/admin/upgrades)
        |                              |
        v                              v
  +-----------+    LISTEN/NOTIFY   +----------+
  | Service  |<-------------------| Database |
  |          |---(discover)------>|          |
  |          |---(status)-------->| upgrade  |
  +----------+                    +----------+
        |
        |--- docker compose pull   (pre-download images)
        |--- git checkout vX.Y.Z   (switch code)
        |--- sb migrate up         (apply migrations)
        |--- docker compose up -d  (start services)
        |--- health check          (verify success)
```

**Key design decisions:**

- **Advisory lock** prevents multiple service instances from running simultaneously.
- **Database-backed state** in the `public.upgrade` table means the service can restart without losing track of pending upgrades.
- **File-based maintenance mode** (`~/statbus/maintenance/active`) lets Caddy serve the maintenance page without any service involvement during the actual downtime window.
- **Stale maintenance cleanup** on service startup removes leftover maintenance files from interrupted upgrades.

## Configuration

Edit `.env.config` and run `./sb config generate` to apply changes.

| Key | Default | Description |
|-----|---------|-------------|
| `UPGRADE_CHANNEL` | *(unset)* | **An exception, not a requirement — an ordinary installation sets nothing here.** The channel is derived from `CADDY_DEPLOYMENT_MODE`: `standalone` → `stable`, `private` → `stable`, `development` → `local`. Write this key only for a box that deliberately LEADS, e.g. `prerelease` on a box that should see release candidates before a statistical office does; a written value always wins over the derivation (STATBUS-307). Accepted values: `local`, `stable`, `prerelease`. To target a specific version once, use `./sb upgrade register <version>` then `./sb upgrade schedule <version>`. |
| `UPGRADE_CHECK_INTERVAL` | `6h` | How often the service polls GitHub. Any Go duration string (`30m`, `6h`, `24h`). |
| `UPGRADE_AUTO_DOWNLOAD` | `true` | Pre-download Docker images for discovered releases. Set to `false` on metered connections. |
| `GITHUB_TOKEN` | *(unset)* | Optional fine-grained, read-only, repository-scoped GitHub token used by release REST requests and invocation-scoped HTTPS `git fetch`. Anonymous HTTPS remains the default. Fresh `.env.config` files document a commented entry, but `./sb config generate` never inserts the key into an existing file. A process environment value wins over `.env.config`; the value is never propagated to another installation. |

Create an optional token at <https://github.com/settings/personal-access-tokens/new>. Without it, the GitHub API allows 60 requests/hour; with it, 5000 requests/hour. The release gate's anonymous deployability probes intentionally ignore this token so customer-path deployability remains tested.

SSB fleet policy records authentication in `cloud.sh` rather than relying on convention. The manually driven Norway and demo boxes are anonymous sentinels, as are country-shaped slots. Automated dev may use a token. Harness happy install/upgrade proofs stay anonymous, while recovery arcs receive the workflow token because they test recovery behavior rather than anonymous transport.

## Running a specific commit (the edge channel is retired)

The `edge` channel tracked every commit pushed to `master` and auto-scheduled
each one for immediate upgrade. It is **retired** (King, 2026-08-19): no box
follows master unattended, and no role derives it, so it cannot be configured.

What that removed is *continuous* tracking. Running one specific commit is
unchanged and still works exactly as before:

```bash
./sb upgrade register <commit_short>
./sb upgrade schedule <commit_short>
```

The commit is verified, backed up, migrated, health-checked and rolled back on
failure by the same lifecycle a tagged release uses — the difference is that a
human names the target, once, instead of the box taking whatever master happened
to have.

Why it went: every property that made edge useful for testing also made it
unsafe to leave running. Commits were deployed with no review, migrations
arrived without a release cycle to validate them, and a box could move under you
between two glances at it. A named commit keeps the capability and removes the
autopilot.

## Operating the Service

### systemd (recommended for production)

The unit file is at `ops/statbus-upgrader.service`. It uses a template (`%i`) so each deployment slot gets its own instance, named after the slot's Linux user (`statbus-upgrader@<user>.service`, e.g. `statbus-upgrader@statbus` on a standalone box, `statbus-upgrader@statbus_demo` on a cloud slot).

`./sb install` installs and enables it for you, as a **user** unit: it copies the template to `~/.config/systemd/user/statbus-upgrader@.service`, runs `systemctl --user daemon-reload`, enables the instance, and turns on lingering (`loginctl enable-linger`) so it runs without a login session. No `sudo` and no system unit are involved.

View logs (as the slot's user):

```bash
journalctl --user -u statbus-upgrader@$USER -f
```

The service restarts automatically on failure (`Restart=always`, `RestartSec=30`). Exit code 42 signals a binary self-update -- systemd treats it as a success (`SuccessExitStatus=42`) and restarts the service with the new binary.

### CLI commands

```bash
# Fetch GitHub releases and register them as candidates (one-shot, no service needed)
./sb upgrade check

# List registered upgrade candidates and their status
./sb upgrade list

# Register a specific release tag or commit as a candidate (prerequisite for schedule)
./sb upgrade register v2026.03.1

# Queue an already-registered candidate to run (the service executes it within
# seconds of the scheduling NOTIFY)
./sb upgrade schedule v2026.03.1

# Queue an upgrade with a full database recreate instead of migrations
./sb upgrade schedule v2026.03.1 --recreate

# Run the upgrader in the foreground (for debugging)
./sb upgrader
./sb upgrader --verbose

# Dispatch a scheduled upgrade inline without going through the service
# (useful when the service is stopped or you want to run the upgrade
# in the current shell for debugging).
./sb install
```

`./sb install` is the unified entrypoint. When a scheduled row exists it claims it atomically and runs the same pipeline the service uses (backup, checkout, migrate, restart, health-check, rollback on failure). If the service unit is active, it gets restarted at the end so it picks up the new binary. See `doc/upgrade-timeline.md` for the full state-detection ladder.

Version format: `vYYYY.MM.PATCH` (e.g., `v2026.03.1`) or 8-char `commit_short` (e.g., `abc1234f`).

### Database recreate (`--recreate`)

The `--recreate` flag tells the upgrader to destroy and recreate the database from scratch instead of running incremental migrations. The full migration history is applied to a fresh database.

```bash
./sb upgrade register v2026.03.1
./sb upgrade schedule v2026.03.1 --recreate
```

**When to use:**

- Development or demo servers where data is disposable.
- When migrations have accumulated to the point where a fresh start is cleaner.
- When a migration bug makes incremental upgrade impossible.

**What happens:**

The upgrade follows the same lifecycle as a normal upgrade (steps 1-19 in the table above), except step 13 replaces `sb migrate up` with a full database recreate (`delete-db` + `create-db`). All existing data is destroyed. The rsync backup is still taken before the recreate (step 6), so automatic rollback works: if the recreate or any subsequent step fails, the service restores the backed-up database volume.

**This flag is destructive.** Never use it on a production server with real data. It is intended for dev/demo environments only.

### Admin UI

Navigate to `/admin/upgrades` in the StatBus web interface. The page shows all discovered upgrades with their status and provides buttons to:

- **Upgrade Now** -- schedules immediate execution (with confirmation dialog)
- **Unschedule** -- cancels a pending scheduled upgrade
- **Retry** -- resets a failed/rolled-back upgrade for re-execution
- **Skip** -- marks a version as skipped so it won't be retried
- **Report Issue** -- opens a pre-filled GitHub issue for failed upgrades

The page auto-refreshes every 30 seconds. Upgrades with database migrations are flagged with a database icon.

## Upgrade Lifecycle

An upgrade runs in two halves split by a binary swap — the OLD binary does the safe preparation and the destructive pre-swap steps, then hands off; the NEW binary's process finishes the pipeline. In outline (the step-by-step walkthrough with every gate is `doc/upgrade-timeline.md`; the decision logic is `doc/upgrade-recovery-model.md`):

1. **Pre-flight** (no marker yet) -- downgrade/platform/disk/signature checks; reject cleanly before anything destructive.
2. **Marker + warm-up** -- the `upgrade-in-progress` marker is written (from here a crash is resumable); images pre-pulled.
3. **Read-only window ON** -- external writes are blocked for the destructive phase (an accident-guard; `doc/read-only-upgrade-window.md`). Maintenance page ON; app/worker/rest stopped; **database stopped**.
4. **Snapshot** -- the stopped volume is rsync'd to `~/statbus-upgrade-snapshots/pre-upgrade-active/` (atomic dir-rename commit; this is the rollback artifact).
5. **Fetch + binary swap** -- the target's git objects are fetched (no checkout yet), the new `./sb` lands on disk, and the process exits so the NEW binary takes over.
6. **New binary's pipeline** -- checkout of the exact target, boot migration of the daemon's own small floor only, then the guarded resume: the upgrade's migration delta applies exactly once, services start, the health check must pass, maintenance turns OFF, the read-only window lifts, and the row reaches `completed`. Once the window is OFF the box is serving on purpose and recovery completes it, never rolls it back.

There is no post-completion archive step -- the forensic tar was removed (the persistent snapshot dir is the single backup artifact).

## Rollback

### What happens on failure -- classify, then act

A failed step is classified before anything acts (`doc/upgrade-recovery-model.md`):

- **Transient** (recognized: DB unreachable, fetch stall) -- retried in-process with backoff; if it clears, the upgrade continues; if it exhausts, it is treated as no-longer-transient.
- **Deterministic, box BEHIND the target** -- automatic **rollback**: git and config restored to the previous version, the database restored from the pre-upgrade snapshot, services restarted, `rolled_back_at` + `error` recorded. The read-only window guarantees the restore loses no external data.
- **Deterministic, box AT the target** (e.g. the new version cannot pass its health check) -- the upgrade **PARKS** instead of rolling back: the row stays `in_progress` with `recovery_parked_at` set, the box stays up and idle (no crash loop), and one alert fires. A parked upgrade resolves when you schedule a fix release (its claim displaces the park) or run the install entrypoint for one fresh attempt.
- **Unknown** -- the service stops loudly and waits for a person; it neither retries nor rolls back on an error it cannot name.

### Manual binary rollback

If the `sb` binary self-update causes problems:

```bash
# Roll back to the previous sb binary (saved as sb.old)
./sb upgrade self-rollback
```

### Retrying after a rollback

Re-dispatch through the normal scheduling path -- never by editing the table by hand:

```bash
./sb upgrade schedule v2026.03.1
```

`schedule` atomically resets the row (including any park marker) and queues it; the service claims it on its next tick, or run the install entrypoint to dispatch immediately. The **Retry** button in the admin UI at `/admin/upgrades` does the same thing.

## Maintenance Mode

During an upgrade, users see a maintenance page instead of the application.

**The maintenance folder.** `~/statbus/maintenance/` holds exactly what StatBus writes for Caddy to serve while the database and the app may be down. Caddy mounts it read-only, and nothing else from the host besides the static page in `ops/maintenance/`. The folder is defined in `cli/internal/maintenance`, and every writer takes its path from there. It holds:

- `active`: the maintenance marker. While it exists, every page answers with the maintenance page and HTTP 503.
- `upgrade-progress.log`: a link to the current upgrade's log, served at `/upgrade-progress.log`.
- `logs/`: run logs and support bundles, served at `/logs/<name>`. Each name has an unguessable part, which keeps a log private to whoever was given its link.
- `monitor.json`, `monitor.status` and `monitor.critical`: the health reading served at `/monitor`.

**How it works:**

1. The upgrader creates `~/statbus/maintenance/active` (a plain text file).
2. Caddy checks for this file on every request via a `file` matcher in the Caddyfile.
3. If the file exists, Caddy serves `ops/maintenance/maintenance.html` with HTTP 503.
4. The `/upgrade-progress.log` path is excluded from maintenance mode, so the maintenance page can show live progress. It is public on purpose: during an upgrade the database and app are down, so there is no login, and whoever opens the site must see what the upgrade is doing. Earlier upgrade logs are private under `/logs/`, by their unguessable names.
5. The maintenance page auto-refreshes every 5 seconds and checks if the app is back. Once it gets a non-503 response, it redirects the user automatically.
6. If the upgrade takes longer than 10 minutes, the maintenance page shows a warning.

**Volume mounts** in `caddy/docker-compose.yml` that enable this:

```yaml
volumes:
  - ../maintenance:/statbus-maintenance:ro      # The maintenance folder
  - ../ops/maintenance:/maintenance-page:ro     # HTML page
```

**The upgrade that introduces the folder.** Earlier releases kept the marker in `~/statbus-maintenance/` and the live log and run logs in `tmp/`. During that upgrade the running Caddy keeps the earlier mounts until the upgrade recreates it, so the new release, when it starts, hard-links every run log into the folder (one file under two names, so the old Caddy still shows the lines it appends), copies the marker, and makes the live log link, and it leaves the old paths in place. A release older than the run logs folder (v2026.12.1 and before) keeps its live log in `tmp/upgrade-logs/`; when the new release moves that log into the folder, it hard-links it into `tmp/logs/` and points `tmp/upgrade-progress.log` there, so the old Caddy keeps showing it. Once the upgrade has completed, the post-upgrade install removes `~/statbus-maintenance`, `tmp/logs`, `tmp/upgrade-progress.log` and `tmp/monitor.*`. Until Caddy is recreated, `/monitor` shows the last reading the earlier release wrote. A rollback before completion finds the old paths intact, and turning maintenance off removes the marker in both places.

**Stale cleanup:** On startup, the service checks if a maintenance file exists but no upgrade is actually in progress. If so, it removes the file.

## Database Tracking

### `public.upgrade` table

Tracks the full lifecycle of every discovered release.

| Column | Type | Description |
|--------|------|-------------|
| `id` | `integer` | Auto-generated primary key |
| `version` | `text` | Release tag (e.g., `v2026.03.1`), unique |
| `commit_sha` | `text` | Git commit SHA from release manifest |
| `is_prerelease` | `boolean` | Whether this is a pre-release |
| `summary` | `text` | Release title |
| `changes` | `text` | Full release body / changelog |
| `release_url` | `text` | GitHub release page URL |
| `has_migrations` | `boolean` | Whether the release includes database migrations |
| `from_version` | `text` | Version the server was running before this upgrade started |
| `discovered_at` | `timestamptz` | When the service first saw this release |
| `scheduled_at` | `timestamptz` | When this upgrade was scheduled (set by operator or service) |
| `started_at` | `timestamptz` | When execution began |
| `completed_at` | `timestamptz` | When the upgrade finished successfully |
| `error` | `text` | Error message if the upgrade failed |
| `rolled_back_at` | `timestamptz` | When rollback finished (only if `error` is set) |
| `skipped_at` | `timestamptz` | When the operator chose to skip this version |
| `docker_images_downloaded` | `boolean` | Whether Docker images have been pre-downloaded |
| `backup_path` | `text` | Filesystem path to the pre-upgrade database backup |

**Lifecycle constraint:** The table enforces a CHECK constraint ensuring valid state transitions:
- `completed_at` requires `started_at`
- `started_at` requires `scheduled_at`
- Cannot be both skipped and completed
- `rolled_back_at` requires `error`
- Cannot be both completed and have an error
- Cannot be both completed and rolled back

**RLS policies:** `admin_user` has full access; `authenticated` has read-only access.

### `public.system_info` table

Key-value store for system-wide settings.

| Key | Default | Description |
|-----|---------|-------------|
| `upgrade_channel` | `stable` | Current upgrade channel (derived from `CADDY_DEPLOYMENT_MODE`, or declared explicitly) |
| `upgrade_check_interval` | `6h` | Check interval |
| `upgrade_auto_download` | `true` | Auto-download setting |

The upgrader reads configuration from `.env` (generated from `.env.config`), not from this table. The table provides visibility into the current settings from the admin UI.

### Release manifest

Each GitHub release includes a `release-manifest.json` asset with:

```json
{
  "version": "v2026.03.1",
  "commit_sha": "abc123def456...",
  "prerelease": false,
  "has_migrations": true,
  "images": { "app": "ghcr.io/statisticsnorway/statbus-app:v2026.03.1" },
  "binaries": {
    "linux-amd64": { "url": "https://...", "sha256": "..." },
    "linux-arm64": { "url": "https://...", "sha256": "..." }
  }
}
```

The service uses the manifest to verify the git checkout SHA (detecting tag spoofing) and to find the correct `sb` binary for self-update.

## Troubleshooting

### Service won't start: "another upgrader is already running"

The service acquires a PostgreSQL advisory lock (`pg_try_advisory_lock(hashtext('upgrade_daemon'))`). If a previous instance crashed without releasing it, the lock is automatically freed when the database connection closes. Check for stale connections:

```bash
echo "SELECT pid, state, query FROM pg_stat_activity WHERE application_name = 'statbus-upgrade-daemon'" | ./sb psql
```

If the connection is gone but the error persists, restart the database container:

```bash
docker compose restart db
```

### Upgrade stuck in "in progress"

Check the progress log:

```bash
cat maintenance/upgrade-progress.log
```

If the service crashed mid-upgrade, the maintenance file may be stale. The service cleans it automatically on next startup. To clean manually:

```bash
rm ~/statbus/maintenance/active
```

### GitHub rate limiting

Without `GITHUB_TOKEN`, the API allows only 60 requests/hour. The service fetches up to 30 releases per check. Set a token:

```bash
# In systemd override
sudo systemctl edit statbus-upgrader@statbus_no
# Add:
# [Service]
# Environment=GITHUB_TOKEN=ghp_xxxxxxxxxxxxx
```

### Health check fails after upgrade

The service retries the health check 5 times at 5-second intervals. If it still fails, the upgrade is rolled back. Common causes:

- The new version has a startup bug -- check `docker compose logs app`
- Port configuration changed -- verify `.env` has the correct `CADDY_HTTP_PORT`
- Database migrations failed silently -- check `docker compose logs db`

### Pre-download fills disk

Docker images accumulate. The service does not prune old images, only old backup archives (keeps the 3 most recent). Clean up manually:

```bash
docker image prune -a --filter "until=720h"   # Remove images older than 30 days
```

### Self-update failed

If the `sb` binary update fails, the error is recorded in `public.system_info` under the key `self_update_error`. The previous binary is preserved as `sb.old`:

```bash
# Check the error
echo "SELECT value FROM public.system_info WHERE key = 'self_update_error'" | ./sb psql

# Roll back to previous binary
./sb upgrade self-rollback
```

### Database backup/restore

The database data directory is owned by the postgres container user. The upgrader uses `sudo rsync` for backup and restore. Ensure the service user has passwordless sudo for rsync:

```bash
# /etc/sudoers.d/statbus-backup
statbus_no ALL=(ALL) NOPASSWD: /usr/bin/rsync
```

### Snapshot retention

The upgrader keeps one upgrade snapshot: `~/statbus-upgrade-snapshots/pre-upgrade-active/`, replaced by the next upgrade's snapshot. Archives you take yourself with `./sb db snapshot create` go to `<project>/dbdumps/<slot>_<timestamp>.snapshot.tar.gz`; `./sb db snapshot purge --keep N` keeps the newest N of this slot.
