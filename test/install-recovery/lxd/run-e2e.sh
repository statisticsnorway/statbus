#!/usr/bin/env bash
# The browser specs' instance (w3ypj2): one LXD guest on the shared fleet host,
# installed from a commit's own per-commit images with Norway's BRREG selection loaded,
# with an e2e admin whose password the caller made (never committed).
#
#   run-e2e.sh up <commit> <password-file> <env-out>
#       builds e2e-base-<label>-hardened-nothing-installed and -installed-<label>-standalone
#       (lxd-backend.sh catalog functions, own e2e-base prefix), loads the BRREG selection,
#       forks e2e-<label>-<run>, creates e2e.admin@statbus.org there and writes
#       E2E_GUEST, E2E_GUEST_IP and E2E_MARKER to <env-out>.
#   run-e2e.sh down <env-out>
#       deletes the fork and this commit's e2e bases, frees the slot and marker.
#
# Concurrency: the run holds one admission slot (ops/lxd-fleet/admission.sh) under
# its own e2e.* marker for its whole life, so it counts against LXD_HOST_SLOTS like
# any fork. fleet-busy.sh treats e2e.* markers and e2e-* guests like manual guests:
# bounded by capacity, never something a fault fleet or smoke run waits for. The
# e2e-base prefix keeps these bases out of the release catalog (s2-base-*).
set -euo pipefail
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
export LXD_BASE_PREFIX=e2e-base LXD_FORK_PREFIX=e2e HARNESS_LXD_BACKEND=1
: "${LXD_HOST:?LXD_HOST=root@<fleet host> required (ops/lxd-fleet/up.sh)}"
cmd=${1:?usage: run-e2e.sh up <commit> <password-file> <env-out> | down <env-out>}

if [ "$cmd" = down ]; then
    env_out=${2:?env-out required}
    # shellcheck disable=SC1090
    source "$env_out"
    export LXD_CANDIDATE=$E2E_LABEL
    source "$ROOT/test/install-recovery/lib/lxd-backend.sh"
    source "$ROOT/ops/lxd-fleet/marker.sh"
    source "$ROOT/ops/lxd-fleet/admission.sh"
    [ -z "${E2E_GUEST:-}" ] || _lxd_host lxc delete "$E2E_GUEST" --force || true
    for b in $(_lxd_host lxc list -c n --format csv | grep -E "^e2e-base-${E2E_LABEL}-" || true); do
        _lxd_mark "delete e2e base $b"
        _lxd_host lxc delete "$b" --force || true
    done
    [ -z "${E2E_SLOT:-}" ] || lxd_slot_release "$LXD_HOST" "$E2E_SLOT" "$E2E_MARKER"
    lxd_marker_release "$LXD_HOST" "$E2E_MARKER"
    exit 0
fi

[ "$cmd" = up ] || { echo "unknown command $cmd" >&2; exit 2; }
ref=${2:?commit required} pwfile=${3:?password file required} env_out=${4:?env-out required}
source "$ROOT/test/install-recovery/lib/candidate-ref.sh"
candidate_ref_resolve "$ROOT" "$ref" || exit 2
[ "$CANDIDATE_REF_KIND" = commit ] || { echo "REFUSE: run-e2e.sh installs a commit, got $ref" >&2; exit 2; }
label=$CANDIDATE_REF_LABEL sha=$CANDIDATE_REF_SHA
missing=$(candidate_ref_missing_images "$sha") || exit 2
[ -z "$missing" ] || { echo "REFUSE: ${sha:0:12} has no per-commit images: $missing" >&2; exit 2; }
export LXD_CANDIDATE=$label INSTALL_TARGET_COMMIT=$sha
source "$ROOT/test/install-recovery/lib/lxd-backend.sh"
source "$ROOT/test/install-recovery/lib/data-helpers.sh"
source "$ROOT/ops/lxd-fleet/marker.sh"
source "$ROOT/ops/lxd-fleet/admission.sh"

marker="e2e.${GITHUB_RUN_ID:-manual}-${label}-$$"
guest="e2e-${label}-${GITHUB_RUN_ID:-manual}"
printf 'E2E_LABEL=%q\nE2E_MARKER=%q\n' "$label" "$marker" > "$env_out"
lxd_marker_acquire_wait "$LXD_HOST" "$marker"
export LXD_MARKER_ID=$marker
lxd_slot_acquire "$LXD_HOST" "$marker" "${E2E_SLOT_WAIT_S:-2700}"
printf 'E2E_SLOT=%q\n' "$LXD_SLOT" >> "$env_out"

installed=installed-$label-standalone
lxd_base_for_candidate "$label" "$installed"
base=$(_lxd_checkpoint_base "$label" "$installed")
printf 'E2E_GUEST=%q\n' "$guest" >> "$env_out"
_lxd_fork_from_base "$base" "$guest" "$installed"
# The data a development slot holds and the specs read: Norway's settings, regions,
# classifications and data sources (samples/norway/getting-started.sql) and the BRREG
# selection imported through the import jobs, as samples/norway/brreg/brreg-import-selection.sh
# loads a slot. The specs name Norway's regions, sources and units.
VM_EXEC bash -c 'cd ~/statbus && USER_EMAIL=test@statbus.org bash samples/norway/brreg/brreg-import-selection.sh'
wait_for_worker_quiesce "$guest" "${E2E_IMPORT_WAIT_S:-1800}"

# The e2e admin, with the caller's password (app/tests/e2e/README.md).
pw=$(tr -d '\n' < "$pwfile")
[[ "$pw" =~ ^[A-Za-z0-9#]+$ ]] || { echo "REFUSE: password must be [A-Za-z0-9#]" >&2; exit 2; }
# The SQL travels on stdin, so the password is on no command line on the host or guest.
printf "SELECT email FROM public.user_create(p_display_name => 'E2E Admin', p_email => 'e2e.admin@statbus.org', p_statbus_role => 'admin_user'::statbus_role, p_password => '%s');\n" "$pw" \
    | VM_EXEC bash -c 'cd ~/statbus && ./sb psql -v ON_ERROR_STOP=1'
printf 'E2E_GUEST_IP=%q\n' "$VM_IP" >> "$env_out"
_lxd_mark "e2e guest $guest ready at $VM_IP (commit ${sha:0:12})"
