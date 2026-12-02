#!/bin/sh
set -e

# A one-off container of the db image runs its command instead of the
# server: `docker compose run --rm db sb migrate up` (and the Kubernetes
# migrate Job) execute sb against the running database and exit. Only no
# command, or `postgres`, starts the server, so a one-off container never
# opens a second postmaster on the data volume.
if [ "$#" -gt 0 ] && [ "$1" != "postgres" ] && [ "$1" != "--serve" ]; then
    exec "$@"
fi

# The server runs under sb db supervise (cli/internal/dbsupervise): sb is
# the container's main process and runs this script again, with --serve, as
# its child. The container stays up while PostgreSQL is stopped for an
# upgrade snapshot or restore; SIGINT/SIGTERM reach sb, which gives
# PostgreSQL a fast shutdown.
if [ "${1:-}" != "--serve" ]; then
    exec /usr/local/bin/sb db supervise -- "$0" --serve
fi

# Arguments for the postgres command, not including "postgres" itself.
# These will be passed to the original docker-entrypoint.sh.
PG_PARAMS=""

# Core configuration parameters that should always be set via command line
# to ensure they are applied regardless of postgresql.conf content.
PG_PARAMS="$PG_PARAMS -c config_file=/etc/postgresql/postgresql.conf" # Ensure our config file is loaded.
# The following logging settings are crucial for Docker integration and override postgresql.conf
PG_PARAMS="$PG_PARAMS -c logging_collector=off"
PG_PARAMS="$PG_PARAMS -c log_destination=stderr"

# Dynamic memory configuration (overrides postgresql.conf)
# All memory settings are derived from DB_MEM_LIMIT in .env.config (single source of truth).
# These are calculated by the CLI and passed via environment variables.
PG_PARAMS="$PG_PARAMS -c shared_buffers=${DB_SHARED_BUFFERS:-2GB}"
PG_PARAMS="$PG_PARAMS -c maintenance_work_mem=${DB_MAINTENANCE_WORK_MEM:-1GB}"
PG_PARAMS="$PG_PARAMS -c effective_cache_size=${DB_EFFECTIVE_CACHE_SIZE:-6GB}"
PG_PARAMS="$PG_PARAMS -c work_mem=${DB_WORK_MEM:-256MB}"
# temp_buffers must be set at server startup; cannot be changed after temp tables are accessed
PG_PARAMS="$PG_PARAMS -c temp_buffers=${DB_TEMP_BUFFERS:-1GB}"
# wal_buffers controls WAL write buffering; larger values reduce disk I/O
PG_PARAMS="$PG_PARAMS -c wal_buffers=${DB_WAL_BUFFERS:-122MB}"
# max_connections: STATBUS needs ~25 peak (worker + PostgREST + admin)
PG_PARAMS="$PG_PARAMS -c max_connections=${DB_MAX_CONNECTIONS:-30}"
# WAL sizing: large imports generate massive WAL; scale with memory
PG_PARAMS="$PG_PARAMS -c max_wal_size=${DB_MAX_WAL_SIZE:-4GB}"
PG_PARAMS="$PG_PARAMS -c min_wal_size=${DB_MIN_WAL_SIZE:-1GB}"
# WAL compression: reduces I/O volume ~50% at low CPU cost
PG_PARAMS="$PG_PARAMS -c wal_compression=lz4"

# Default logging levels (these match postgresql.conf but will be overridden if DEBUG=true)
# These values are set here to be passed as command-line arguments,
# which take precedence over postgresql.conf settings.
# STATBUS-188: "log" (not "fatal") so postgres's own crash notices — "server
# process (PID n) was terminated by signal N", "automatic recovery in
# progress" — reach docker logs; those lines are emitted at LOG severity,
# which "fatal" silently filtered out (the July-14 evidence hole: three
# crash-recovery cycles left no reachable root-event evidence). ERROR/WARNING
# chatter stays suppressed — they sit below LOG in the severity ordering.
LOG_MIN_MESSAGES="log" # Default, matches postgresql.conf
LOG_MIN_DURATION_STATEMENT="1000" # Default, matches postgresql.conf

# Check DEBUG environment variable (default to false if not set)
if [ "${DEBUG:-false}" = "true" ]; then
  echo "DEBUG mode is true. Adjusting PostgreSQL log levels to INFO and 0ms."
  LOG_MIN_MESSAGES="INFO"
  LOG_MIN_DURATION_STATEMENT="0"
  
  # Enable auto_explain for detailed query plan analysis in debug mode.
  # safeupdate stays loaded alongside it (postgresql.conf, STATBUS-604).
  echo "DEBUG mode: Enabling auto_explain for import performance debugging."
  PG_PARAMS="$PG_PARAMS -c session_preload_libraries=safeupdate,auto_explain"
  PG_PARAMS="$PG_PARAMS -c auto_explain.log_min_duration=100"      # Log plans for queries > 100ms
  PG_PARAMS="$PG_PARAMS -c auto_explain.log_analyze=true"          # Include actual timings and row counts
  PG_PARAMS="$PG_PARAMS -c auto_explain.log_buffers=true"          # Include buffer usage statistics
  PG_PARAMS="$PG_PARAMS -c auto_explain.log_nested_statements=true" # Capture queries inside functions/procedures
  PG_PARAMS="$PG_PARAMS -c auto_explain.log_format=text"           # Use text format for better readability
fi

PG_PARAMS="$PG_PARAMS -c log_min_messages=${LOG_MIN_MESSAGES}"
PG_PARAMS="$PG_PARAMS -c log_min_duration_statement=${LOG_MIN_DURATION_STATEMENT}"

# STATBUS-161: INIT-INCOMPLETE SENTINEL check — intercept the postgres image's
# "Skipping initialization" path BEFORE we exec the official entrypoint below.
#
# WHY HERE: this wrapper is the container entrypoint (postgres/docker-compose.yml
# entrypoint override) and runs on EVERY boot; the official docker-entrypoint.sh
# we exec at the end owns the initdb-vs-"Skipping initialization" decision (it
# inits only an empty PGDATA). init-db.sh writes .statbus-init-incomplete as its
# first act and removes it as its last, so its PRESENCE means a prior init never
# finished. Under `restart: unless-stopped` (postgres/docker-compose.yml) an
# aborted init-db exits the container, docker restarts it, and the official
# entrypoint would otherwise see a non-empty PGDATA and report the half-built
# cluster HEALTHY ("Skipping initialization") — the exact STATBUS-151 mechanism (a
# [1/8] validation refuse became a baffling downstream pg_restore role error).
# Wiping PGDATA here forces a clean re-init, re-hitting the original failure
# LOUDLY every boot until the cause is fixed, then succeeding on the first boot
# after (init doing its job on an empty volume — NOT a standing self-heal).
#
# SAFETY (STATBUS-161 AC#3, by construction): the wipe fires ONLY when the sentinel
# is present AND PGDATA is a non-empty path. The sentinel exists only in clusters
# init-db.sh created and never finished — a completed init removed it, and a PGDATA
# created any other way (plain postgres, a restored volume) never had it — so a
# healthy cluster is UNWIPEABLE. A hand-planted sentinel is deliberate intent
# (no-wrong-without-intent).
#
# A kill during initdb itself, or between initdb and the init-db.sh hook, leaves
# a cluster without the sentinel. The on-disk check below plants it for them.
STATBUS_PGDATA="${PGDATA:-/var/lib/postgresql/data}"

# NO USER DATABASE ON DISK (ayq66p): a markerless cluster whose files hold no
# database other than initdb's own is incomplete, decided from the files and
# never from whether postgres answers. initdb lays the cluster out in a fixed
# order: bootstrap writes template1 as base/1, post-bootstrap copies it to
# template0 (base/4) and postgres (base/5), with OIDs fixed since PostgreSQL 15.
# Every database created afterwards, StatBus's app database first, gets an OID
# of at least 16384 (FirstNormalObjectId), so its directory is base/<oid> with
# oid >= 16384, or sits under a tablespace in pg_tblspc. A cluster with neither
# was killed before init-db.sh created any data (during initdb's bootstrap, the
# rc.04 finding where postgres never accepts connections), so planting the
# sentinel lets the wipe above re-initialize it. A cluster that has one goes on
# to the completion marker check below, which never deletes.
statbus_has_user_database() {
    [ -n "$(ls -A "$STATBUS_PGDATA/pg_tblspc" 2>/dev/null)" ] && return 0
    for statbus_db_dir in "$STATBUS_PGDATA"/base/*; do
        statbus_db_oid=${statbus_db_dir##*/}
        case "$statbus_db_oid" in
            ''|*[!0-9]*) continue ;;
        esac
        [ "$statbus_db_oid" -ge 16384 ] && return 0
    done
    return 1
}
if [ -d "$STATBUS_PGDATA" ] && [ ! -f "$STATBUS_PGDATA/.statbus-init-complete" ] \
    && [ ! -f "$STATBUS_PGDATA/.statbus-init-incomplete" ] \
    && [ -n "$(ls -A "$STATBUS_PGDATA" 2>/dev/null)" ] && ! statbus_has_user_database; then
    echo "No completion marker in $STATBUS_PGDATA and no database beyond initdb's template0, template1 and postgres; initialization never reached StatBus data." >&2
    touch "$STATBUS_PGDATA/.statbus-init-incomplete"
fi
if [ -n "$STATBUS_PGDATA" ] && [ -f "$STATBUS_PGDATA/.statbus-init-incomplete" ]; then
    echo "FATAL-RECOVERY: a previous database initialization NEVER COMPLETED (sentinel $STATBUS_PGDATA/.statbus-init-incomplete present)." >&2
    echo "  A half-initialized cluster would otherwise boot 'healthy' but be missing roles/schema (STATBUS-151)." >&2
    echo "  Wiping the partial PGDATA and re-running initialization from scratch — the original failure repeats loudly until its cause is fixed." >&2
    find "$STATBUS_PGDATA" -mindepth 1 -delete
fi

# COMPLETION MARKER (ayq66p): init-db.sh writes $PGDATA/.statbus-init-complete as
# its last act. It is positive proof that StatBus initialization finished. A
# non-empty PGDATA without it is either a cluster initialized before the marker
# existed, or one whose first start was killed (during initdb, or before or
# inside the init-db.sh hook). The official entrypoint would boot either as
# healthy ("Skipping initialization"), so tell them apart here: start postgres
# on its socket only and look for the roles and database init-db.sh creates.
# Present: an older complete cluster, so write the marker and boot. Absent:
# refuse, leaving .statbus-init-refused for ./sb install, which re-plants
# .statbus-init-incomplete so the wipe above re-initializes. A cluster postgres
# cannot start is refused without that file: it may hold data. Data is never
# deleted here; deletion stays behind the sentinel.
STATBUS_INIT_COMPLETE="$STATBUS_PGDATA/.statbus-init-complete"
STATBUS_INIT_REFUSED="$STATBUS_PGDATA/.statbus-init-refused"
statbus_refuse() {
    touch "$STATBUS_INIT_REFUSED" 2>/dev/null || true
    echo "FATAL: the database in $STATBUS_PGDATA never finished its first initialization ($1)." >&2
    echo "  It is refused so it cannot run as an empty database. Run ./sb install to re-initialize it." >&2
    exit 1
}
if [ -d "$STATBUS_PGDATA" ] && [ ! -f "$STATBUS_INIT_COMPLETE" ] && [ -n "$(ls -A "$STATBUS_PGDATA" 2>/dev/null)" ]; then
    if [ ! -s "$STATBUS_PGDATA/PG_VERSION" ]; then
        statbus_refuse "no PG_VERSION, initdb did not finish"
    fi
    echo "No completion marker in $STATBUS_PGDATA; checking for the StatBus roles on a socket-only start."
    # Prepare PGDATA as docker-entrypoint.sh (docker_create_db_directories)
    # does before it starts postgres. Clusters from older images belong to
    # that image's postgres uid (101 up to v2026.09, 999 since), so postgres
    # cannot open them until they are handed over.
    chmod 00700 "$STATBUS_PGDATA" || :
    mkdir -p /run/postgresql || :
    chmod 03775 /run/postgresql || :
    find "$STATBUS_PGDATA" \! -user postgres -exec chown postgres '{}' +
    find /run/postgresql \! -user postgres -exec chown postgres '{}' +
    STATBUS_PROBE_LOG=$(gosu postgres mktemp)
    if ! gosu postgres pg_ctl -D "$STATBUS_PGDATA" -w -t 300 -l "$STATBUS_PROBE_LOG" \
        -o "$PG_PARAMS -c listen_addresses=''" start >/dev/null; then
        cat "$STATBUS_PROBE_LOG" >&2
        rm -f "$STATBUS_PROBE_LOG"
        # A cluster postgres cannot start may still hold data, so it is not
        # marked for re-initialization. Its postgres log above names the cause.
        echo "FATAL: postgres could not start on $STATBUS_PGDATA to check whether its first initialization finished." >&2
        echo "  It holds a database beyond initdb's own, so the data is left untouched." >&2
        echo "  Fix the cause in the postgres log above, then run ./sb install. If the data is not needed, plant $STATBUS_PGDATA/.statbus-init-incomplete (Docker volume <slot>-db-data) to re-initialize it." >&2
        exit 1
    fi
    STATBUS_FOUND=$(gosu postgres psql -X -U postgres -d postgres -tA \
        -v app_db="${POSTGRES_APP_DB:-}" -v app_user="${POSTGRES_APP_USER:-}" -v notify_user="${POSTGRES_NOTIFY_USER:-}" <<'EOSQL' || echo error
SELECT (SELECT count(*) FROM pg_roles WHERE rolname IN ('authenticator', 'anon', 'authenticated', 'notify_reader', :'app_user', :'notify_user')) = 6
   AND EXISTS (SELECT FROM pg_database WHERE datname = :'app_db');
EOSQL
)
    gosu postgres pg_ctl -D "$STATBUS_PGDATA" -m fast -w stop >/dev/null
    rm -f "$STATBUS_PROBE_LOG"
    # Only a query that ran and answered 'f' proves the roles are missing.
    # Any other outcome (psql failed, timed out, could not log in) says
    # nothing about the data, so the cluster is left untouched.
    case "$STATBUS_FOUND" in
        t) ;;
        f) statbus_refuse "the StatBus roles and database are missing" ;;
        *)
            echo "FATAL: could not check $STATBUS_PGDATA for the StatBus roles (psql answered: $STATBUS_FOUND)." >&2
            echo "  It holds a database beyond initdb's own, so the data is left untouched." >&2
            echo "  Fix the cause in the psql error above, then run ./sb install. If the data is not needed, plant $STATBUS_PGDATA/.statbus-init-incomplete (Docker volume <slot>-db-data) to re-initialize it." >&2
            exit 1
            ;;
    esac
    echo "The StatBus roles and database exist; this cluster predates the completion marker. Writing it."
    touch "$STATBUS_INIT_COMPLETE"
    rm -f "$STATBUS_INIT_REFUSED"
fi

echo "Handing off to /usr/local/bin/docker-entrypoint.sh postgres $PG_PARAMS"
# The `docker-entrypoint.sh` script (from the base PostgreSQL image)
# will handle PGDATA initialization, chown/chmod, and then
# exec gosu postgres postgres $PG_PARAMS
exec /usr/local/bin/docker-entrypoint.sh postgres $PG_PARAMS
