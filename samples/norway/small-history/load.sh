#!/bin/bash
#
set -e # Exit on any failure for any command
set -u # Treat unset variables as an error

# Initialize variables with defaults
source "$(dirname "${BASH_SOURCE[0]}")/../../upload-columns.sh"
CLI_EXTRA_ARGS=""
DEBUG=${DEBUG:-}

# Check for required USER_EMAIL environment variable
if [ -z "${USER_EMAIL:-}" ]; then
  echo "Error: USER_EMAIL environment variable must be set"
  exit 1
fi

WORKSPACE="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && cd ../../.. && pwd )"

# Verify user exists in auth.users
if ! $WORKSPACE/sb psql -t -c "select id from public.user where email = '${USER_EMAIL}'" | grep -q .; then
  echo "Error: No user found with email ${USER_EMAIL}"
  exit 1
fi

if [ -n "${DEBUG:-}" ]; then
  set -x # Print all commands before running them - for easy debugging.
  CLI_EXTRA_ARGS=" --verbose"
fi

pushd $WORKSPACE

echo "Setting up Statbus for Norway"
$WORKSPACE/sb psql < samples/norway/getting-started.sql

echo "Adding import definitions for BRREG units"
$WORKSPACE/sb psql < samples/norway/brreg/create-import-definition-hovedenhet-2024.sql
$WORKSPACE/sb psql < samples/norway/brreg/create-import-definition-underenhet-2024.sql

# Note: Use relative paths for \copy to work both locally and in Docker
# (Docker psql runs with -w /statbus, so relative paths resolve correctly)
YEARS=$(ls samples/norway/small-history/*-enheter.csv | sed -E 's/.*\/([0-9]{4})-enheter\.csv/\1/' | sort -u)

echo "Creating import jobs for each year"
for YEAR in $YEARS; do
    echo "Creating import jobs for year: $YEAR"

    # Create import jobs for hovedenhet (legal units)
    $WORKSPACE/sb psql -c "
    WITH def AS (SELECT id FROM public.import_definition where slug = 'brreg_hovedenhet_2024')
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, description, note, user_id, review)
    SELECT def.id,
           'import_hovedenhet_${YEAR}_small_history',
           '${YEAR}-01-01'::DATE,
           'infinity'::DATE,
           'Import Job for BRREG Hovedenhet ${YEAR} Small History',
           'This job handles the import of BRREG Hovedenhet small history data for ${YEAR}.',
           (select id from public.user where email = '${USER_EMAIL}'),
           'never'
    FROM def
    ON CONFLICT (slug) DO NOTHING;"

    # Create import jobs for underenhet (establishments)
    $WORKSPACE/sb psql -c "
    WITH def AS (SELECT id FROM public.import_definition where slug = 'brreg_underenhet_2024')
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, description, note, user_id, review)
    SELECT def.id,
           'import_underenhet_${YEAR}_small_history',
           '${YEAR}-01-01'::DATE,
           'infinity'::DATE,
           'Import Job for BRREG Underenhet ${YEAR} Small History',
           'This job handles the import of BRREG Underenhet small history data for ${YEAR}.',
           (select id from public.user where email = '${USER_EMAIL}'),
           'never'
    FROM def
    ON CONFLICT (slug) DO NOTHING;"
done

echo "Loading data into import tables"
for YEAR in $YEARS; do
    echo "Loading data for year: $YEAR"

    # Load hovedenhet (legal units) data
    echo "Loading hovedenhet data for $YEAR"
    columns=$(state_upload_columns_of_table "import_hovedenhet_${YEAR}_small_history")
    $WORKSPACE/sb psql -c "\copy public.import_hovedenhet_${YEAR}_small_history_upload ($columns) FROM 'samples/norway/small-history/${YEAR}-enheter.csv' WITH CSV HEADER;"

    # Load underenhet (establishments) data
    echo "Loading underenhet data for $YEAR"
    columns=$(state_upload_columns_of_table "import_underenhet_${YEAR}_small_history")
    $WORKSPACE/sb psql -c "\copy public.import_underenhet_${YEAR}_small_history_upload ($columns) FROM 'samples/norway/small-history/${YEAR}-underenheter.csv' WITH CSV HEADER;"
done

#echo "Running worker processing to process import jobs"
#$WORKSPACE/sb psql -c "SELECT worker.process_tasks();"

echo "Checking import job states"
$WORKSPACE/sb psql -c "SELECT slug, state FROM public.import_job WHERE slug LIKE '%small_history' ORDER BY slug;"

popd
