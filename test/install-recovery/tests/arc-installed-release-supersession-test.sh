#!/bin/bash
# The two arcs that end on a failed upgrade (rollback-pair-terminal,
# restore-broke-reattempt) record the installed A as a stable release and then
# assert that the newer failed upgrade is still 'failed' (jz84kz). This test
# runs those two arc helpers on real rows, with the product's own
# upgrade_supersede_older between them, and shows the assertion turning red
# under the rule that was replaced (release_status ranked before version: the
# down migration of 20261001163000).
#
# It works in a throwaway database cloned from the migrated seed
# (POSTGRES_SEED_DB) and drops it on exit.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"
if ! echo 'SELECT 1;' | ./sb psql -t -A >/dev/null 2>&1; then
    # PG Tests sets ARC_ROW_STATE_REQUIRE_DB=1, where a skip would be a pass
    # that tested nothing.
    [ "${ARC_ROW_STATE_REQUIRE_DB:-0}" = 1 ] && { echo "FAIL: no database reachable via ./sb psql" >&2; exit 1; }
    echo "SKIP: no local database (./sb psql)"; exit 0
fi
SEED_DB=$(./sb dotenv -f .env get POSTGRES_SEED_DB)
SCRATCH_DB="arc_supersession_$$"
echo "CREATE DATABASE $SCRATCH_DB TEMPLATE $SEED_DB;" | PGDATABASE=postgres ./sb psql -q -v ON_ERROR_STOP=1 >/dev/null
cleanup() { echo "DROP DATABASE IF EXISTS $SCRATCH_DB;" | PGDATABASE=postgres ./sb psql -q >/dev/null 2>&1 || true; }
trap cleanup EXIT
export PGDATABASE=$SCRATCH_DB

# Local shim with VM_EXEC's contract: run the command as a shell in the
# checkout, where ~/statbus is this repository.
VM_EXEC() { bash -c "${3//\~\/statbus/$ROOT}"; }
BASE_SHA=$(printf 'a%.0s' $(seq 1 40))
B_FULL=$(printf 'b%.0s' $(seq 1 40))
eval "$(sed -n '/^arc_record_installed_as_release()/,/^}/p; /^arc_assert_failed_outlives_installed_release()/,/^}/p' test/install-recovery/lib/arc-helpers.sh)"

rows_as_the_arc_leaves_them() {
    ./sb psql -q -t -A -v ON_ERROR_STOP=1 >/dev/null <<SQL
DELETE FROM public.upgrade WHERE commit_sha IN ('$BASE_SHA', '$B_FULL');
INSERT INTO public.upgrade (commit_sha, committed_at, summary, state, scheduled_at, started_at, completed_at, commit_version, commit_tags, log_relative_file_path)
VALUES ('$BASE_SHA', now() - interval '1 day', 'A, installed', 'completed', now(), now(), now(), 'v2026.12.2-rc.05-10-gaaaaaaaaa', ARRAY['v2026.12.2-rc.05-10-gaaaaaaaaa'], 'fixture-a.log');
INSERT INTO public.upgrade (commit_sha, committed_at, summary, state, scheduled_at, started_at, error, commit_version)
VALUES ('$B_FULL', now(), 'B, failed', 'failed', now(), now(), 'fixture failure', 'v2026.12.2-rc.05-11-gbbbbbbbbb');
SQL
}
installer_applies_the_rule() { echo "CALL public.upgrade_supersede_older('$BASE_SHA', 0);" | ./sb psql -q -t -A -v ON_ERROR_STOP=1 >/dev/null 2>&1; }

rows_as_the_arc_leaves_them
arc_record_installed_as_release
installer_applies_the_rule
arc_assert_failed_outlives_installed_release "$B_FULL"

DOWN=$(ls migrations/20261001163000_*.down.sql)
./sb psql -q -v ON_ERROR_STOP=1 < "$DOWN" >/dev/null
rows_as_the_arc_leaves_them
arc_record_installed_as_release
installer_applies_the_rule
if OUT=$(arc_assert_failed_outlives_installed_release "$B_FULL" 2>&1); then
    echo "FAIL: the arc assertion passed under the replaced rule: $OUT" >&2; exit 1
fi
case "$OUT" in
    *"got 'completed/release/newer/superseded'"*) echo "  ✓ under the replaced rule the same assertion fails: B is superseded" ;;
    *) echo "FAIL: the assertion failed for another reason: $OUT" >&2; exit 1 ;;
esac
echo "PASS: arc-installed-release-supersession"
