#!/bin/bash
# Throwaway gate fixtures for test/k8s/gates.sh, all on base commit $1, pushed
# to test/c1b7dx-* refs (deleted after the run) with their Images runs started:
#   happy    adds a setting (happy-upgrade, killed-after-commit)
#   frame    as happy, and its statbus-upgrader frame differs (a label), so
#            happy-upgrade sees the upgrader pod move to it (0edbym)
#   failing  adds a setting and a migration that changes data on a gate site
#            and then fails (failed-migration, killed-during-rollback)
#   big      as failing, and it also rewrites public.k8s_gate_pad when present,
#            so the rollback's restore copies hundreds of MB (a kill mid-rsync)
#   noimg    empty commit with no Images run (missing-images; the upgrader marks
#            its row failed 20 min after discovery, so make it just before the run)
#   unsigned empty unsigned commit (unsigned-target)
# Prints the six SHAs.
#
#   test/k8s/gate-fixtures.sh <base-commit>
{
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
clone=$root/tmp/fixture-clone
[ -d $clone/.git ] || git clone -q "$(git -C "$root" remote get-url origin)" $clone
cd $clone
git fetch -q origin
base=$(git rev-parse "$1")
# The failing migration is versioned at the time the fixtures are made, so
# it follows every migration of the base, as a release's new migration does.
# A fixed older version falls below the source's daemon floor once master
# moves past it, and the rollback's floor replay then applies it too
# (2026-12-17 flux walk: ROLLBACK_SCHEMA_FLOOR_FAILED).
# Two migrations, each one transaction with its db.migration row (skvfnn):
# the first changes data and commits, the second fails, as a release whose
# later migration fails. Only the rollback's snapshot restore undoes the first.
# Both versions are valid timestamps in the same minute (seconds 00 and 01).
stamp=$(date -u +%Y%m%d%H%M)
mig_change=migrations/${stamp}00_k8s_rollback_test_changes_data
mig=migrations/${stamp}01_k8s_rollback_test_fails_on_purpose
# add_setting: the target adds .env key K8S_GATE_SETTING, as a release adds
# a setting: its config generate writes it, and Compose gives it to app and
# db. happy-upgrade sees it reach the app pod; failed-migration sees the
# rollback take it from the db's settings again (9ffe6m). It also changes
# the generated Caddyfile, as a release may: the standalone site answers
# with header X-K8s-Gate, which happy-upgrade sees served (skjn5m).
add_setting() {
    perl -0pi -e 's/(\tfmt\.Fprintf\(&b, "PUBLIC_BROWSER_REST_URL=%s\\n", cfg\.BrowserAPIURL\)\n)/$1\tfmt.Fprintf(&b, "K8S_GATE_SETTING=set-by-the-target\\n")\n\tclasses.declare("K8S_GATE_SETTING", RestartApp, RestartDB)\n/' cli/internal/config/config.go
    perl -0pi -e 's/(\n      PUBLIC_DEBUG: [^\n]*\n)/$1      K8S_GATE_SETTING: \${K8S_GATE_SETTING:?K8S_GATE_SETTING must be set in the generated .env}\n/' docker-compose.app.yml
    perl -0pi -e 's/(\n    environment:\n)/$1      K8S_GATE_SETTING: \${K8S_GATE_SETTING:?K8S_GATE_SETTING must be set in the generated .env}\n/' postgres/docker-compose.yml
    perl -0pi -e 's/(\n\{\{\.Domain\}\} \{\n)/$1    header X-K8s-Gate "set-by-the-target"\n/' caddy/templates/standalone.caddyfile.tmpl
    for f in cli/internal/config/config.go docker-compose.app.yml postgres/docker-compose.yml; do
        grep -q K8S_GATE_SETTING $f || { echo "gate-fixtures: no place for K8S_GATE_SETTING in $f" >&2; exit 1; }
    done
    grep -q X-K8s-Gate caddy/templates/standalone.caddyfile.tmpl || { echo "gate-fixtures: no place for X-K8s-Gate in caddy/templates/standalone.caddyfile.tmpl" >&2; exit 1; }
    git add cli/internal/config/config.go docker-compose.app.yml postgres/docker-compose.yml caddy/templates/standalone.caddyfile.tmpl
}
fixture() { # message [plain|pad] [git commit flags] [setting|frame]
    git checkout -q --detach $base
    if [ -n "${2:-}" ] || [ -n "${4:-}" ]; then add_setting; fi
    if [ "${4:-}" = frame ]; then
        printf '\n# THROWAWAY gate fixture (0edbym): a frame of its own.\nLABEL org.statbus.k8s-gate="frame fixture"\n' >> cli/Dockerfile.upgrader
        git add cli/Dockerfile.upgrader
    fi
    if [ -n "${2:-}" ]; then
        { cat <<'EOF'
-- THROWAWAY gate fixture (c1b7dx), on a test/c1b7dx-* ref deleted after the
-- run. On a gate site (public.k8s_gate_probe exists, created by
-- test/k8s/run.sh) it changes data and commits; the next migration fails,
-- so only the rollback's snapshot restore brings the data back. Without the
-- probe (the image's seed build) it does nothing, so the images build.
BEGIN;
DO $$ BEGIN
  IF to_regclass('public.k8s_gate_probe') IS NOT NULL THEN
    UPDATE public.k8s_gate_probe SET v = 'changed by the failing migration' WHERE true;
  END IF;
EOF
          [ "$2" = pad ] && cat <<'EOF'
  -- The walk creates the pad before the upgrade, so it is in the snapshot:
  -- rewriting it makes the restore copy those pages back.
  IF to_regclass('public.k8s_gate_pad') IS NOT NULL THEN
    UPDATE public.k8s_gate_pad SET v = reverse(v) WHERE true;
  END IF;
EOF
          cat <<'EOF'
END $$;
COMMIT;
EOF
        } > $mig_change.up.sql
        cat > $mig.up.sql <<'EOF'
-- THROWAWAY gate fixture (c1b7dx): fails on a gate site, after the
-- migration before it changed data. Without the probe it does nothing.
BEGIN;
DO $$ BEGIN
  IF to_regclass('public.k8s_gate_probe') IS NOT NULL THEN
    RAISE EXCEPTION 'k8s rollback gate: fails on purpose';
  END IF;
END $$;
COMMIT;
EOF
        for m in $mig_change $mig; do
            printf -- '-- THROWAWAY (c1b7dx), see the up migration.\nSELECT 1;\n' > $m.down.sql
        done
        git add $mig_change.up.sql $mig_change.down.sql $mig.up.sql $mig.down.sql
        git commit -q -m "$1"
    else
        git ${3:-} commit -q --allow-empty -m "$1"
    fi
    git rev-parse HEAD
}
H=$(fixture "THROWAWAY gate fixture: happy-upgrade target, adds a setting (c1b7dx, ref deleted after the run)" "" "" setting)
R=$(fixture "THROWAWAY gate fixture: happy-upgrade target with a frame of its own (0edbym, ref deleted after the run)" "" "" frame)
F=$(fixture "THROWAWAY gate fixture: failing migration (c1b7dx, ref deleted after the run)" plain)
B=$(fixture "THROWAWAY gate fixture: failing migration rewriting the pad, for a mid-rsync kill (c1b7dx, ref deleted after the run)" pad)
N=$(fixture "THROWAWAY gate fixture: no images (c1b7dx, ref deleted after the run)")
U=$(fixture "THROWAWAY gate fixture: unsigned target (c1b7dx, ref deleted after the run)" "" "-c commit.gpgsign=false")
git push -q -f origin $H:refs/heads/test/c1b7dx-happy $R:refs/heads/test/c1b7dx-frame $F:refs/heads/test/c1b7dx-failing-migration $B:refs/heads/test/c1b7dx-failing-big \
    $N:refs/heads/test/c1b7dx-no-images $U:refs/heads/test/c1b7dx-unsigned 2>&1 | grep -v '^remote' || true
for r in test/c1b7dx-happy test/c1b7dx-frame test/c1b7dx-failing-migration test/c1b7dx-failing-big test/c1b7dx-unsigned; do gh workflow run images.yaml --ref $r; done
git -C "$root" fetch -q origin test/c1b7dx-happy test/c1b7dx-frame test/c1b7dx-failing-migration test/c1b7dx-failing-big test/c1b7dx-no-images test/c1b7dx-unsigned
echo "happy=$H frame=$R failing=$F big=$B noimages=$N unsigned=$U"
exit
}
