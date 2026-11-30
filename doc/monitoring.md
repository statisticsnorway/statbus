# Health and monitoring

StatBus judges its own health and reports one answer, for a person at the server and for the monitoring system an office already runs. This guide says what is checked, what each answer asks you to do, and how to connect Nagios, Icinga, Zabbix or an HTTP monitor such as Uptime Kuma.

## The reading

`./sb monitor status` prints one reading:

```
StatBus WARNING - site certificate expires in 18 days
services ok - 5/5 running
api ok - API ready
site warning - certificate expires in 18 days
disk ok - 94 GB free
backups ok - newest backup 6h ago
upgrader ok - upgrader active
worker ok - 0 failed in the last hour, 0 stuck
```

The first line is the overall status, the worst of the checks, with the check that set it. One line per check follows. The upgrader measures every 60 seconds and keeps the latest reading; `./sb monitor status` shows that reading, and `./sb monitor status --live` measures now. A reading older than three minutes is reported as unknown, because the upgrader that refreshes it has stopped.

| Status | Exit code | Meaning |
|---|---|---|
| ok | 0 | Nothing to do. |
| warning | 1 | Something needs attention soon; StatBus still serves. |
| upgrading | 1 | A planned upgrade is running; users see a maintenance page for its few minutes. |
| critical | 2 | StatBus is down, or will be soon without action. |
| unknown | 3 | A check could not be measured, or the reading is stale. |

## The checks

| Check | Ok | Warning | Critical | What to do |
|---|---|---|---|---|
| services | the 5 serving containers run and the database is healthy | | a container is down or the database is not healthy | `./sb ps` shows which; `./sb logs <service>` says why; `./sb start` starts them. |
| api | the REST API answers its readiness check | | it does not | `./sb logs rest`. |
| site | the site answers over HTTPS; the certificate has more than 21 days | the certificate expires within 21 days | the site does not answer, or the certificate expires within 7 days | Renew or install the certificate: [Custom TLS Certificates](DEPLOYMENT.md#custom-tls-certificates). A Let's Encrypt certificate renews by itself; a warning means renewal is failing (`./sb logs proxy`). |
| disk | free space is above the recommended 40 GB | below the recommended 40 GB | below the minimum 20 GB | Free space, or move backups to a larger disk. The limits can be set with `STATBUS_DISK_MIN_GB` and `STATBUS_DISK_RECOMMENDED_GB` in `.env.config`. |
| backups | the newest daily backup is younger than one backup interval and two hours | older than that | older than two intervals and two hours, or no backup yet | `./sb db backup create` takes one now; see [Database backup and restore](DEPLOYMENT.md#database-backup-and-restore). With `BACKUP_ENABLED=false` the check reports ok and says backups are disabled. |
| upgrader | the upgrader runs | it is not running, or the last upgrade failed | an upgrade is parked, waiting for a person | Run `./sb install`, the rescue for a failed or parked upgrade: [How to upgrade](upgrades.md#how-to-upgrade). |
| worker | no failed or stuck background tasks in the last hour | 1 to 5 failed tasks in the last hour | more than 5 failed, or a task stuck for over an hour | `./sb logs worker`; a failed import job explains itself on its page in StatBus. |

## Connecting a monitoring system

### Nagios and Icinga

The text output is already a Nagios plugin: its first line is the plugin's status line and its exit code is the plugin's state. Define a command that runs it on the StatBus server, for example through NRPE:

```
command[check_statbus]=/home/statbus/statbus/sb monitor status
```

### Zabbix

`./sb monitor template zabbix` prints a Zabbix 7 template. Its header holds the agent's `UserParameter`, which runs `./sb monitor status --format json` on the server; import the template and link it to the StatBus host.

### Uptime Kuma, UptimeRobot and other HTTP monitors

The site serves the reading at `https://<your StatBus address>/monitor`. It answers 200 when StatBus is ok, warning or upgrading, and 503 when it is critical or unknown, so an HTTP monitor needs no agent on the server. The address stays reachable during maintenance. `./sb monitor template uptime` prints the address and the statuses to expect.

## Notifications from upgrades

Upgrades can also announce themselves: `UPGRADE_CALLBACK` in `.env.config` runs a command on every upgrade start, success, failure and park. `ops/notify-slack.sh` is a ready example for Slack.
