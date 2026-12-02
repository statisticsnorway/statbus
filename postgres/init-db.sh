#!/bin/bash
# Unified initialization script for PostgreSQL database
# Exit on error, unbound variable, or any failure in a pipeline
set -euo pipefail

# Enable debug mode if DEBUG is set to true or 1
if [[ "${DEBUG:-}" == "true" || "${DEBUG:-}" == "1" ]]; then
  set -x  # Print all commands before running them
fi

# STATBUS-161: INIT-INCOMPLETE SENTINEL — write it as the VERY FIRST act, before
# the validation refuse below can abort us. init-db.sh runs only inside the
# postgres image's initdb.d hook (i.e. on a fresh, empty PGDATA that initdb just
# created), so reaching this line means a fresh init is starting. If ANYTHING
# after this — the validation refuse, a crash, an OOM — aborts init-db before the
# [8/8] removal, the sentinel survives in PGDATA and start-postgres.sh wipes +
# re-inits on the next boot instead of letting the half-built cluster masquerade
# as healthy ("Skipping initialization"). See STATBUS-151 for the mechanism this
# closes; the removal is the last line of this script.
STATBUS_INIT_SENTINEL="${PGDATA:-/var/lib/postgresql/data}/.statbus-init-incomplete"
touch "$STATBUS_INIT_SENTINEL"

# FAIL FAST: Validate required environment variables
# These are set by docker-compose from .env file
required_vars=(
    "POSTGRES_APP_DB"
    "POSTGRES_APP_USER"
    "POSTGRES_APP_PASSWORD"
    "POSTGRES_AUTHENTICATOR_PASSWORD"
    "POSTGRES_NOTIFY_USER"
    "POSTGRES_NOTIFY_PASSWORD"
)

echo "init-db [1/8]: validate required environment variables" >&2
echo "Validating required environment variables..."
missing_vars=()
for var in "${required_vars[@]}"; do
    if [ -z "${!var:-}" ]; then
        missing_vars+=("$var")
    fi
done

if [ ${#missing_vars[@]} -gt 0 ]; then
    echo "Error: Required environment variables are not set:"
    for var in "${missing_vars[@]}"; do
        echo "  - $var"
    done
    echo ""
    echo "These should be set in the .env file and passed via docker-compose."
    echo "Run './sb config generate' to create the .env file."
    exit 1
fi

# HARD REFUSE: POSTGRES_NOTIFY_USER and POSTGRES_APP_USER must be distinct
# roles. init-db.sh creates POSTGRES_APP_USER first (section 3) then tries to
# CREATE USER "$POSTGRES_NOTIFY_USER" later (section 7) — if the two names
# collide, that second CREATE USER fails "role already exists" on EVERY
# fresh cluster under this config, deterministically, ~180 lines and several
# minutes into the script. Catching it here instead — one actionable line at
# validation time, before any cluster object is created.
if [ "$POSTGRES_NOTIFY_USER" = "$POSTGRES_APP_USER" ]; then
    echo "Error: POSTGRES_NOTIFY_USER and POSTGRES_APP_USER are both '$POSTGRES_APP_USER'." >&2
    echo "  These must be distinct roles — the notify-reader login user is created" >&2
    echo "  separately from the app user later in this script, and a fresh cluster" >&2
    echo "  will fail to initialize (CREATE USER: role already exists) if they collide." >&2
    echo "  Fix POSTGRES_NOTIFY_USER in .env.config (regenerate with: ./sb config generate)." >&2
    exit 1
fi

# The postgres role already exists as the default superuser

echo "init-db [2/8]: template database + extensions" >&2
echo "Creating template database with extensions..."

# Create and configure template database
psql -v ON_ERROR_STOP=1 <<'EOF'
CREATE DATABASE "template_statbus"
  ENCODING   'utf-8'
  -- Activate the chosen locale
  LC_COLLATE 'en_US.utf8'
  LC_CTYPE   'en_US.utf8'
  --LC_COLLATE 'nb_NO.utf8'
  --LC_CTYPE   'nb_NO.utf8'
  --LC_COLLATE 'ru_RU.utf8'
  --LC_CTYPE   'ru_RU.utf8'
  --LC_COLLATE 'ky_KG.utf8'
  --LC_CTYPE   'ky_KG.utf8'
  template = template0;

-- Set database-wide defaults
ALTER DATABASE "template_statbus" SET datestyle TO 'ISO, DMY';
ALTER DATABASE "template_statbus" SET client_encoding TO 'UTF8';
ALTER DATABASE "template_statbus" SET standard_conforming_strings TO on;
ALTER DATABASE "template_statbus" SET check_function_bodies TO true;
ALTER DATABASE "template_statbus" SET xmloption TO content;
ALTER DATABASE "template_statbus" SET client_min_messages TO warning;
ALTER DATABASE "template_statbus" SET row_security TO on;
\c "template_statbus"

-- Add basic extensions
CREATE EXTENSION IF NOT EXISTS "pg_trgm";
-- Disable pgtap since it adds a lot of functions to public, and we don't currently use ut in statbus.
--CREATE EXTENSION IF NOT EXISTS "pgtap";
CREATE EXTENSION IF NOT EXISTS "plpgsql_check";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
CREATE EXTENSION IF NOT EXISTS "pgjwt"; -- Depends on pgcrypto
CREATE EXTENSION IF NOT EXISTS "pg_hashids";
CREATE EXTENSION IF NOT EXISTS "btree_gist";
CREATE EXTENSION IF NOT EXISTS "http";
CREATE EXTENSION IF NOT EXISTS "sql_saga";
CREATE EXTENSION IF NOT EXISTS "hypopg";
CREATE EXTENSION IF NOT EXISTS "index_advisor";
CREATE EXTENSION IF NOT EXISTS "pg_stat_statements";  -- Load before pg_stat_monitor according to doc.
CREATE EXTENSION IF NOT EXISTS "pg_stat_monitor";
CREATE EXTENSION IF NOT EXISTS "pg_graphql";
-- The extension pg_safeupdate is loaded for the PostgREST roles only, to
-- prevent DELETE/UPDATE without a WHERE via the API. The arming statement
-- (ALTER ROLE authenticator SET session_preload_libraries = safeupdate) is
-- NOT in a migration — a role GUC is cluster state (pg_db_role_setting) that
-- pg_dump cannot carry, so a seed-restored box would silently lose it. It is
-- set below at role creation (BIRTH half) and re-armed by
-- migrations/post_restore.sql on every migrate up (RE-ARM half). See doc-025 D.

UPDATE pg_database SET datistemplate='true' WHERE datname='template_statbus';
EOF

# Use environment variables from .env (or Dockerfile defaults if not set)
echo "Using database configuration:"
echo "  App DB: $POSTGRES_APP_DB"
echo "  App User: $POSTGRES_APP_USER"

echo "init-db [3/8]: app user + database" >&2
echo "Creating deployment-specific database user and database..."
# Create deployment-specific database user and database
psql -v ON_ERROR_STOP=1 -c "CREATE USER \"$POSTGRES_APP_USER\" WITH PASSWORD '$POSTGRES_APP_PASSWORD' CREATEDB;"
psql -v ON_ERROR_STOP=1 -c "CREATE DATABASE \"$POSTGRES_APP_DB\" WITH template template_statbus OWNER \"$POSTGRES_APP_USER\";"

echo "init-db [4/8]: authentication roles (authenticator, anon, authenticated)" >&2
echo "Setting up authentication roles..."
# Create authenticator role for PostgREST
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "CREATE ROLE authenticator NOINHERIT NOCREATEDB NOCREATEROLE NOSUPERUSER LOGIN PASSWORD '$POSTGRES_AUTHENTICATOR_PASSWORD';"

# Create anon and authenticated roles
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "CREATE ROLE anon NOLOGIN NOINHERIT NOCREATEDB NOCREATEROLE NOSUPERUSER;"
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "CREATE ROLE authenticated NOLOGIN NOINHERIT NOCREATEDB NOCREATEROLE NOSUPERUSER;"

# Grant roles to authenticator
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "GRANT anon TO authenticator;"
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "GRANT authenticated TO authenticator;"

# Role GUCs (cluster-level: ALTER ROLE ... SET writes pg_db_role_setting, a
# CLUSTER catalog that pg_dump CANNOT carry). This is the BIRTH half of
# doc-025 D's dual home: init-db.sh arms these at cluster creation;
# migrations/post_restore.sql RE-ARMS them on every `migrate up` (incl.
# seed-restored boxes). WHY BOTH: a fresh install that restores an at-target
# seed skips the Migrations step entirely (checkMigrationsDone → HasPending=false),
# so `migrate up` — and thus post_restore.sql — never runs at install time.
# Without arming them here, such a box would run without safeupdate + the
# statement/lock timeouts (and the STATBUS-110 read-only exemption) until its
# first upgrade. authenticator + authenticated both exist by this point.
#   (1) STATBUS-110 read-only-window PostgREST-listener exemption (doc-023).
#   (2) mirror of migration 20240102000000's role GUCs (timeouts + safeupdate).
# ON_ERROR_STOP: a silently-failed arming statement would recreate the exact
# silent-loss class this block exists to kill.
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" <<'EOF'
ALTER ROLE authenticator SET default_transaction_read_only = off;
ALTER ROLE authenticated SET statement_timeout = '120s';
ALTER ROLE authenticated SET lock_timeout = '8s';
ALTER ROLE authenticator SET session_preload_libraries = safeupdate;
EOF

echo "init-db [5/8]: auth schema + grants" >&2
# Create auth schema (tables will be created by migrations)
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" -c "CREATE SCHEMA IF NOT EXISTS auth;"

# Grant basic permissions
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" <<'EOF'
-- Grant usage on auth schema
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT USAGE ON SCHEMA auth TO anon;
EOF

echo "init-db [6/8]: STATBUS application roles" >&2
echo "Setting up STATBUS application roles..."
# These roles are used by RLS policies and must exist before snapshot restore
# They are also created by migrations (with IF NOT EXISTS), so this is idempotent
# Using DO blocks with exception handling for idempotent role creation
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" <<'EOF'
-- STATBUS user permission roles (used by RLS policies)
-- Using exception handling for idempotent creation (CREATE ROLE IF NOT EXISTS isn't standard)
DO $$ BEGIN CREATE ROLE admin_user NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE regular_user NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE restricted_user NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE external_user NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Grant these roles to authenticator so PostgREST can switch to them
GRANT admin_user TO authenticator;
GRANT regular_user TO authenticator;
GRANT restricted_user TO authenticator;
GRANT external_user TO authenticator;

-- Role hierarchy: admin inherits regular, regular inherits restricted, etc.
-- These are cluster-level grants (pg_authid), NOT captured by pg_dump.
-- Without these, pg_has_role() checks fail after snapshot restore.
GRANT regular_user TO admin_user;
GRANT restricted_user TO regular_user;
GRANT external_user TO restricted_user;
EOF

echo "init-db [7/8]: notify reader role + user" >&2
echo "Setting up notify reader role and user..."
psql -v ON_ERROR_STOP=1 -d "$POSTGRES_APP_DB" <<EOSQL
-- Create a role for read-only access for the notification listener
CREATE ROLE notify_reader;

-- Grant connect to the database
GRANT CONNECT ON DATABASE "$POSTGRES_APP_DB" TO notify_reader;

-- Grant usage on the public schema. Table permissions will be granted in migrations.
GRANT USAGE ON SCHEMA public TO notify_reader;

-- Create the user and grant the role
CREATE USER "$POSTGRES_NOTIFY_USER" WITH PASSWORD '$POSTGRES_NOTIFY_PASSWORD';
GRANT notify_reader TO "$POSTGRES_NOTIFY_USER";
EOSQL

echo "init-db [8/8]: done" >&2

# STATBUS-161: clear the INIT-INCOMPLETE SENTINEL as the LAST act — reaching here
# means every section committed, so the cluster is complete and must NOT be wiped
# on the next boot. (set -euo pipefail guarantees we only get here on full success;
# any earlier abort leaves the sentinel for start-postgres.sh to act on.)
# The completion marker is written before the sentinel goes: a kill between the
# two leaves both, and the sentinel wins (wipe and re-init). See start-postgres.sh.
touch "${PGDATA:-/var/lib/postgresql/data}/.statbus-init-complete"
rm -f "$STATBUS_INIT_SENTINEL"

echo "Database initialization completed successfully."
