#!/bin/bash
# arc-helpers.sh — shared helpers for the upgrade-arc scenarios (STATBUS-071).
#
# Both arcs (working-arc.sh = the MANY who succeed → re-stamp; failing-arc.sh =
# the FEW who fail → rollback → fresh fix) drive real upgrades through the Albania
# mechanism (register → schedule → the upgrader runs executeUpgrade
# autonomously; NO quiesce, NO ./sb install). This file holds everything they
# share so the two scripts stay thin and can't drift apart.
#
# Relies on (sourced by the caller BEFORE any call): vm-bootstrap.sh (VM_EXEC,
# bootstrap_install_test_vm, install_statbus_at_sha, vm_restart_unit), data-helpers.sh
# (populate_with_demo_data), assertions.sh (assert_health_passes, assert_demo_data_present,
# assert_systemd_active).
# Reads globals the caller sets: VM_NAME, BASE_SHA, V_VERSION, TICK_WAIT_S,
# UPGRADE_BUDGET_S, SB_ARC_TRUSTED_SIGNER.

# trust_arc_signer — trust the ephemeral arc signing key POST-install. install's
# checkSignersDone (install.go:1592-1650) runs `git verify-commit HEAD` against
# every configured UPGRADE_TRUSTED_SIGNER_* and DELETES them all if HEAD doesn't
# verify; the arc key signs B/C, never HEAD=A (a master commit jhf signed), so a
# pre-install arc key is scrubbed. Adding it AFTER install works: `config generate`
# does NOT run checkSignersDone, so the key survives into .env; restarting the
# upgrade unit makes loadTrustedSigners re-read .env WITH arc → the daemon trusts
# B/C. (After B applies, HEAD becomes arc-signed, so later checkSignersDone passes.)
# _probe <remote-command> — run <remote-command> on the VM and echo its stdout on
# success, or "(unknown: <first stderr line, ≤120 chars, single-line>)" on ANY
# failure (transport OR command). PROBES OBSERVE, ASSERTS JUDGE + NO OBSERVATION
# WITHOUT A REASON (STATBUS-143): a probe ALWAYS exits 0 and returns a nameable
# value that carries WHY it failed — so a DETERMINISTIC failure names itself in
# the arc log instead of hiding behind a bare '(unknown)' (that hiding cost a full
# VM run, 29212146524). The reason is BOUNDED (≤120 chars) and newline-stripped:
# the value flows through $() and can reach a later VM_EXEC argument, so a
# multi-line reason would re-import the quoting hazard class STATBUS-021 closed.
# The first stderr line IS the diagnosis; full text is trap-dump material.
_probe() {
    local out rc errfile err
    errfile=$(mktemp)
    out=$(VM_EXEC bash -c "$1" 2>"$errfile"); rc=$?
    err=$(head -n1 "$errfile" 2>/dev/null | tr -d '\r')
    rm -f "$errfile"
    # $() already strips trailing newlines; strip stray CRs too so a caller can
    # compare the value directly without a lossy `tr -d ' '` that would also eat
    # the spaces out of a failure reason (the ratification: newline-stripped, NOT
    # space-stripped). SQL/service values never legitimately contain a CR.
    out=${out//$'\r'/}
    if [ "$rc" -eq 0 ]; then
        printf '%s' "$out"
    else
        printf '(unknown: %.120s)' "$err"
    fi
}

trust_arc_signer() {
    if [ -z "${SB_ARC_TRUSTED_SIGNER:-}" ]; then
        echo "✗ SB_ARC_TRUSTED_SIGNER not set — cannot trust the arc signer; B/C would fail verification" >&2
        exit 1
    fi
    echo ""
    echo "── trusting ephemeral arc signer (post-install) ──"
    VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env.config set UPGRADE_TRUSTED_SIGNER_arc \"${SB_ARC_TRUSTED_SIGNER}\" && ./sb config generate >/dev/null"
    vm_restart_unit "$(upgrade_unit_name)"
    echo "  ✓ arc signer trusted; upgrade unit restarted (loadTrustedSigners re-read .env)"
}

# arc_prepare_box — bring the box to the shared arc starting line: provision →
# install A (base_sha, pinned) → health → assert the upgrader is active →
# trust the arc signer → populate demo data. After this both arcs capture their
# own baseline (working: data snapshot; failing: 3-dim fingerprint) and drive B/C.
arc_prepare_box() {
    bootstrap_install_test_vm "$VM_NAME" ""
    echo ""
    echo "── install A (base_sha ${BASE_SHA:0:8}) ──"
    install_statbus_at_sha "$VM_NAME" "$BASE_SHA"
    assert_health_passes "$VM_NAME"

    # The arc is driven by A's daemon (A=base_sha is post-086 → it HAS
    # register/schedule + executeUpgrade). Confirm the unit is active first —
    # through the shared helper, which polls through the legitimate
    # 'activating' transient (a one-shot read here is the same race the rc.08
    # fleet hit in 5-install-stage-c-systemd-failed: 432's no-block final-act
    # start + Type=notify READY delay vs the arc's immediate check).
    assert_systemd_active "$VM_NAME" || { echo "✗ upgrader unit not active after install A" >&2; exit 1; }
    echo "  ✓ upgrade-service active (daemon will run the arc)"

    trust_arc_signer

    echo ""
    echo "── populate demo data ──"
    populate_with_demo_data "$VM_NAME"
    assert_demo_data_present "$VM_NAME"
}

# dump_signing_diagnostics <sha> — permanent DIAGNOSTIC (AGENTS.md: build the
# tool). Dumps the trust chain the daemon will use to verify <sha> right before
# scheduling: .env.config signer, .env signer (post config-generate),
# tmp/allowed-signers (what git verify-commit reads), and <sha>'s own signature.
# A mismatch pinpoints where the ephemeral-key trust broke. Best-effort.
dump_signing_diagnostics() {
    local sha="$1"
    echo "  ┌─ signing diagnostics (trust chain for ${sha:0:8}) ─"
    echo "  │ .env.config:    $(VM_EXEC bash -c "cd ~/statbus && grep UPGRADE_TRUSTED_SIGNER .env.config || echo '(none)'" 2>/dev/null | tr '\n' ' ')"
    echo "  │ .env:           $(VM_EXEC bash -c "cd ~/statbus && grep UPGRADE_TRUSTED_SIGNER .env || echo '(none)'" 2>/dev/null | tr '\n' ' ')"
    echo "  │ allowed-signers:$(VM_EXEC bash -c "cd ~/statbus && cat tmp/allowed-signers 2>/dev/null || echo '(no file)'" 2>/dev/null | tr '\n' '|')"
    echo "  │ commit sig:     $(VM_EXEC bash -c "cd ~/statbus && git log -1 --format='%G? key=%GK' $sha 2>/dev/null || echo '(unreadable)'" 2>/dev/null | tr '\n' ' ')"
    echo "  └─"
}

# dump_daemon_state <label> — DIAGNOSTIC (BUG-2): the upgrader unit's is-active,
# whether a backend is LISTENing on upgrade_apply, + the recent journal, right
# before scheduling. Reveals whether the post-B-restart daemon was ready when C
# was scheduled. Best-effort; never fails the arc.
dump_daemon_state() {
    local label="$1" unit="$(upgrade_unit_name)"
    echo "  ┌─ daemon state ($label) ─"
    echo "  │ is-active: $(VM_EXEC systemctl --user is-active "$unit" 2>/dev/null | tr -d ' \r\n' || echo '?')"
    echo "  │ LISTEN upgrade_apply backends: $(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT count(*) FROM pg_stat_activity WHERE query = 'LISTEN upgrade_apply';\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo '?')"
    VM_EXEC bash -c "journalctl --user -u $unit --no-pager -n 6 2>/dev/null | sed 's/^/  | /'" 2>/dev/null || true
    echo "  └─"
}

# arc_to <sha> <branch> <label> [expected_state] — drive ONE upgrade through the
# real register→ready→schedule→service-runs→terminal path (0-happy-upgrade
# phases 4-6, generalized). Pre-fetches the target branch so the daemon's
# executeUpgrade can `git checkout` it. expected_state defaults to 'completed'
# (working/fix legs); the failing leg passes 'rolled_back'. Fails loud otherwise.
arc_to() {
    local sha="$1" branch="$2" label="$3" expected="${4:-completed}"
    echo ""
    echo "── arc → ${label} (${sha:0:8}; expect '${expected}') ──"
    # STATBUS-098: do NOT wait for the daemon here — the arc must keep CATCHING the
    # lost-NOTIFY-during-restart class (a wait would mask the product gap). The
    # product fix (daemon claims pending 'scheduled' rows on startup + every 30s
    # heartbeat tick, not only on a live NOTIFY) makes C get claimed within ≤30s of
    # schedule. dump_daemon_state records the daemon state at schedule time.
    dump_daemon_state "before ${label}"
    VM_EXEC bash -c "cd ~/statbus && git fetch origin $branch && git cat-file -e $sha"

    echo "  register ${label}"
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade register $sha 2>&1 | tail -20"
    echo "  wait for candidate ready"
    wait_for_upgrade_candidate_ready "$VM_NAME" "$sha" "$TICK_WAIT_S"

    dump_signing_diagnostics "$sha"

    echo "  schedule ${label} (DB trigger → daemon claims + runs executeUpgrade)"
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $sha 2>&1 | tail -20"

    local start_ts elapsed state_line state pending final=""
    start_ts=$(date +%s)
    while true; do
        elapsed=$(( $(date +%s) - start_ts ))
        if [ "$elapsed" -ge "$UPGRADE_BUDGET_S" ]; then
            echo "✗ ${label}: no terminal state within ${UPGRADE_BUDGET_S}s" >&2
            VM_EXEC bash -c "cd ~/statbus && echo 'SELECT id, state, commit_sha, error FROM public.upgrade ORDER BY id DESC LIMIT 5;' | ./sb psql" >&2 || true
            exit 1
        fi
        # 'failed' is NOT always terminal: the rollback flow deliberately writes
        # state='failed' WITH rollback_finish_pending_at set as the cleanup-only
        # intermediate (cli/internal/upgrade/service.go's
        # LabelFailedRollbackPendingFinish — "the lock and final rolled_back
        # transition are still pending"), then completes failed → rolled_back
        # (or a crash-window heartbeat completes it later,
        # LabelRolledBackFinishRecovery). Breaking on the intermediate misreads
        # designed state as a terminal failure — the rc.09 'failing' arc caught
        # exactly that at t+114s while the row reached rolled_back seconds later.
        # Terminal 'failed' carries rollback_finish_pending_at NULL.
        state_line=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT state || '|' || (rollback_finish_pending_at IS NOT NULL)::text FROM public.upgrade WHERE commit_sha = '$sha' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?")
        state=${state_line%%|*}
        pending=${state_line##*|}
        case "$state" in
            completed|rolled_back) final="$state"; echo "  ${label}: state='$state' (t+${elapsed}s)"; break ;;
            failed)
                if [ "$pending" = true ]; then
                    : # rollback finish pending — designed intermediate, keep polling
                else
                    final="$state"; echo "  ${label}: state='$state' (t+${elapsed}s)"; break
                fi ;;
        esac
        sleep 5
    done
    if [ "$final" != "$expected" ]; then
        echo "✗ ${label} reached '$final', expected '$expected'" >&2
        VM_EXEC bash -c "cd ~/statbus && echo \"SELECT id, state, error FROM public.upgrade WHERE commit_sha = '$sha' ORDER BY id DESC LIMIT 3;\" | ./sb psql" >&2 || true
        exit 1
    fi
}

# Small psql readers for the arc's observable schema change + V's ledger row.
fixture_row_count() {
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT count(*) FROM public.upgrade_arc_fixture;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "ERR"
}
migration_content_hash() {
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT content_hash FROM db.migration WHERE version = ${V_VERSION};\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "ERR"
}
migration_row_count() {
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT count(*) FROM db.migration WHERE version = ${V_VERSION};\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "ERR"
}
# migration_max_version — the highest applied migration version (COALESCE 0 if
# none). The CAT-C forward-recovery arcs (mid-migration / between-migrations /
# mid-tx) assert this == V_VERSION_2 for a COMPLETED upgrade — load-bearing proof
# that forward-recovery re-applied BOTH shared working migrations, not just one.
migration_max_version() {
    VM_EXEC bash -c "cd ~/statbus && echo \"SELECT COALESCE(MAX(version), 0) FROM db.migration;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "ERR"
}

# capture_db_fingerprint — the 3-dim clean-slate fingerprint (STATBUS-071 d).
# Echoes "schema_sha ledger_sha data_sha"; each dim is hashed ON the VM.
#   SCHEMA — pg_dump --schema-only inside the db container, comments + blank lines
#            + trailing whitespace stripped (gold standard: catches table / fn /
#            trigger / policy / sequence residue an information_schema digest misses).
#   LEDGER — db.migration (version,content_hash) ordered.
#   DATA   — BASE tables ONLY {legal_unit, establishment}. Derived tables
#            (statistical_unit, statistical_history) are worker-COMPUTED → a
#            re-derivation between rollback and re-capture would falsely mismatch
#            on a CLEAN rollback; base is pure snapshot-restore and derived=f(base),
#            so base SUFFICES to prove the data clean-slate. (Adding derived +
#            a worker-quiescence-wait is a noted later enhancement.)
_capture_db_schema_once() {
    local fp_user="$1" fp_db="$2"
    VM_EXEC bash -c "cd ~/statbus && docker compose exec -T db pg_dump --schema-only --no-owner --no-privileges -U ${fp_user} ${fp_db}"
}

_capture_db_ledger_hash_once() {
    local raw rc=0
    raw=$(VM_EXEC bash -c "cd ~/statbus && set -o pipefail && echo \"SELECT version::text || ',' || content_hash FROM db.migration ORDER BY version;\" | ./sb psql -t -A | sha256sum | cut -d' ' -f1") || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    printf '%s' "$raw" | tr -d ' \r\n'
}

_capture_db_data_hash_once() {
    local raw rc=0
    raw=$(VM_EXEC bash -c "cd ~/statbus && set -o pipefail && echo \"SELECT md5(coalesce(string_agg(t::text, '|' ORDER BY t::text), '')) FROM public.legal_unit t UNION ALL SELECT md5(coalesce(string_agg(t::text, '|' ORDER BY t::text), '')) FROM public.establishment t;\" | ./sb psql -t -A | sha256sum | cut -d' ' -f1") || rc=$?
    [ "$rc" -eq 0 ] || return "$rc"
    printf '%s' "$raw" | tr -d ' \r\n'
}

_assert_fingerprint_hash_usable() {
    local side="$1" dimension="$2" value="$3"
    local empty_sha="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    if [ -z "$value" ] || [ "$value" = "$empty_sha" ]; then
        echo "✗ INCONCLUSIVE-INFRA: ${side} ${dimension} fingerprint is the empty-input SHA-256; refusing comparison." >&2
        return 1
    fi
    if ! [[ "$value" =~ ^[0-9a-f]{64}$ ]]; then
        echo "✗ INCONCLUSIVE-INFRA: ${side} ${dimension} fingerprint is malformed: '$value'; refusing comparison." >&2
        return 1
    fi
}

_assert_fingerprint_usable() {
    local side="$1" fingerprint="$2"
    local schema_sha ledger_sha data_sha extra
    read -r schema_sha ledger_sha data_sha extra <<< "$fingerprint"
    if [ -n "${extra:-}" ] || [ -z "${data_sha:-}" ]; then
        echo "✗ INCONCLUSIVE-INFRA: ${side} fingerprint does not contain exactly three hashes; refusing comparison." >&2
        return 1
    fi
    _assert_fingerprint_hash_usable "$side" SCHEMA "$schema_sha" || return 1
    _assert_fingerprint_hash_usable "$side" LEDGER "$ledger_sha" || return 1
    _assert_fingerprint_hash_usable "$side" DATA "$data_sha" || return 1
}

capture_db_fingerprint() {
    local label="${1:-fp}"
    local schema_sha ledger_sha data_sha fp_db fp_user schema_file
    # STATBUS-425 M3b (found live, real cross-arc data race — not a product
    # bug, a harness one): every caller of this function across every arc
    # passes the SAME literal label ("baseline", or "rollback-recheck" from
    # assert_fingerprint_matches below) — schema_file was keyed ONLY on that
    # label, never on which arc/fork it belongs to. On Hetzner this is
    # invisible: each arc gets its own throwaway VM (its own filesystem), so
    # a fixed path never collides. This driver (run-arcs.sh) runs many arcs
    # CONCURRENTLY as sibling subshells sharing ONE host filesystem — two
    # arcs calling capture_db_fingerprint baseline at the same moment
    # overwrote each other's tmp/arc-schema-baseline.sql mid-write, and the
    # loser observed a truncated/empty file → the CENTERPIECE GUARD below
    # correctly refused it as INCONCLUSIVE-INFRA (fail-loud, not a silent
    # false pass) but every genuinely-live arc that happened to race lost a
    # real verdict to pure host-filesystem contention. VM_NAME is set by
    # every caller before sourcing this file (each arc's own fork/VM name,
    # already filesystem-safe — alphanumeric and hyphens only, verified
    # across every arcs/*.sh) and is UNIQUE per concurrently-running
    # instance by construction (LXD/Hetzner both refuse duplicate
    # names) — scoping the path on it makes concurrent siblings write to
    # genuinely disjoint files regardless of backend or concurrency.
    schema_file="${HARNESS_ROOT}/tmp/arc-schema-${VM_NAME:-novm}-${label}.sql"
    mkdir -p "$(dirname "$schema_file")"

    # QUIESCE the worker before capturing (071 AC#2 schema-dim determinism; architect
    # call (b) — NOT a rollback bug: data + ledger dims MATCH, and V_fail only RAISEs).
    # statistical_history is hash-partitioned; the worker creates/manages partition
    # schema objects during derivation. Capturing at different derivation states
    # (baseline post-populate vs post-rollback) makes pg_dump --schema-only differ → a
    # FALSE clean-slate mismatch. Derivation is deterministic (hash_slot from the same
    # restored base data → same partitions), so quiescing to the STABLE FINAL state
    # before BOTH captures makes the partition-schema identical. Quiesce stdout → &2
    # so it can't pollute the captured fingerprint; warn (don't fail) on timeout — the
    # diff instrument in assert_fingerprint_matches surfaces any residual.
    wait_for_worker_quiesce "$VM_NAME" "${FP_QUIESCE_MAX_S:-300}" >&2 \
        || echo "  ⚠ worker did not quiesce before fingerprint ($label) — schema dim may be nondeterministic" >&2

    # Read connection params via SEPARATE SIMPLE one-liner VM_EXEC calls. BUG-1: a
    # GIANT multi-statement `bash -c '…db=$(…);…|…'` does NOT survive VM_EXEC's
    # printf-%q + `sudo -i` re-parse (inner assignments never run). Each working dim
    # is ONE plain pipe, no intermediate assignment.
    fp_db=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env get POSTGRES_APP_DB" 2>/dev/null | tr -d ' \r\n')
    fp_user=$(VM_EXEC bash -c "cd ~/statbus && ./sb dotenv -f .env get POSTGRES_ADMIN_USER" 2>/dev/null | tr -d ' \r\n')
    # SCHEMA dim — VM_EXEC pulls the RAW pg_dump (in the db container via the PROVEN
    # `docker compose exec -T db` pattern, 1-boot-advisory:116 / wedge-helpers:89);
    # ALL text-processing (strip + hash) runs on the RUNNER. Doing the strip
    # runner-side lets the nonce filter be BACKSLASH-ANCHORED (the architect's exact
    # form) WITHOUT fighting VM_EXEC's double-quote + %q + sudo-i backslash mangling
    # (a literal-backslash regex inside the VM_EXEC pipe would be mangled — the BUG-1
    # layer lesson). Strip: (1) pg_dump comment lines (^--); (2) the PG18 `\restrict`
    # / `\unrestrict <random-nonce>` psql-meta wrapper lines — a PER-DUMP random token
    # (restore-hardening), NOT DDL; the diff instrument caught it as the ONLY
    # baseline↔rollback diff. Anchored on the literal leading backslash + the trailing
    # space → matches EXACTLY the 2 wrapper lines (verified vs the real dump: a DDL
    # line containing "restrict" like 'restricted_user' is untouched). (3) blank
    # lines. Two same-box quiesced dumps are then byte-identical.
    local schema_raw="${schema_file}.raw"
    if ! _retry_db_read "capture_db_fingerprint($label) schema pg_dump" \
        _capture_db_schema_once "$fp_user" "$fp_db" > "$schema_raw"; then
        rm -f "$schema_raw"
        return 1
    fi
    grep -v '^--' "$schema_raw" 2>/dev/null | grep -vE '^\\(un)?restrict[[:space:]]' | grep '[^[:space:]]' > "$schema_file" || true
    schema_sha=$(sha256sum "$schema_file" 2>/dev/null | cut -d' ' -f1)
    rm -f "$schema_raw"
    # CENTERPIECE GUARD: a silently-failed pg_dump → empty schema → sha256("") on
    # BOTH captures → a VACUOUS clean-slate pass. Fail loud + a SIMPLE diagnostic.
    # return 1 → caller's var=$(...) non-zero under set -e → the arc halts.
    if ! _assert_fingerprint_hash_usable "capture_db_fingerprint($label)" SCHEMA "$schema_sha"; then
        echo "    db=[$fp_db] user=[$fp_user] schema_file=[$schema_file] lines=[$(wc -l <"$schema_file" 2>/dev/null | tr -d ' ')]" >&2
        VM_EXEC bash -c "cd ~/statbus && docker compose exec -T db pg_dump --schema-only --no-owner --no-privileges -U ${fp_user} ${fp_db} 2>&1 | head -5" 2>&1 | sed 's/^/    pgdump: /' >&2 || true
        return 1
    fi
    if ! ledger_sha=$(_retry_db_read "capture_db_fingerprint($label) ledger query" _capture_db_ledger_hash_once); then
        return 1
    fi
    if ! data_sha=$(_retry_db_read "capture_db_fingerprint($label) base-data query" _capture_db_data_hash_once); then
        return 1
    fi
    _assert_fingerprint_hash_usable "capture_db_fingerprint($label)" LEDGER "$ledger_sha" || return 1
    _assert_fingerprint_hash_usable "capture_db_fingerprint($label)" DATA "$data_sha" || return 1
    echo "${schema_sha} ${ledger_sha} ${data_sha}"
}

# assert_fingerprint_matches <label> <baseline> — re-capture + compare byte-for-byte;
# report WHICH dim drifted on mismatch (the clean-slate centerpiece, STATBUS-071 d).
assert_fingerprint_matches() {
    local label="$1" baseline="$2" baseline_schema_label="${3:-baseline}" current
    _assert_fingerprint_usable "baseline ($label)" "$baseline" || exit 1
    current=$(capture_db_fingerprint "rollback-recheck")
    _assert_fingerprint_usable "current ($label)" "$current" || exit 1
    if [ "$current" != "$baseline" ]; then
        echo "✗ CLEAN-SLATE FINGERPRINT MISMATCH (${label})" >&2
        local b_s b_l b_d c_s c_l c_d
        read -r b_s b_l b_d <<< "$baseline"
        read -r c_s c_l c_d <<< "$current"
        if [ "$b_s" != "$c_s" ]; then
            echo "    SCHEMA differs: ${b_s:0:16}… → ${c_s:0:16}…" >&2
            # INSTRUMENT: diff the two raw schema dumps → NAME the differing objects.
            # worker-created hash-partition/facet residue (statistical_history_*) =
            # residual determinism → quiesce harder; a migration table altered/missing
            # = a real recovery bug. Full dumps upload as artifacts (run-arc globs
            # tmp/arc-schema-*.sql).
            # Same VM_NAME-scoped path capture_db_fingerprint now writes (M3b
            # fix above) — these two variables must stay in sync with it or
            # this diagnostic silently diffs stale/wrong-arc files.
            local bf="${HARNESS_ROOT}/tmp/arc-schema-${VM_NAME:-novm}-${baseline_schema_label}.sql"
            local cf="${HARNESS_ROOT}/tmp/arc-schema-${VM_NAME:-novm}-rollback-recheck.sql"
            echo "    schema diff (${bf} vs ${cf}) — first 60 differing lines:" >&2
            diff "$bf" "$cf" 2>/dev/null | head -60 | sed 's/^/      /' >&2 || true
        fi
        [ "$b_l" = "$c_l" ] || echo "    LEDGER differs: ${b_l:0:16}… → ${c_l:0:16}…" >&2
        [ "$b_d" = "$c_d" ] || echo "    DATA   differs: ${b_d:0:16}… → ${c_d:0:16}…" >&2
        exit 1
    fi
    echo "  ✓ clean-slate fingerprint matches (${label})"
}

# ── KILL-ARC driver (STATBUS-071 §9(5) / doc-016) ────────────────────────────
# The DAEMON-DOWN + `./sb install` inline-dispatch variant — DISTINCT from the
# daemon-RUN working/failing arcs. It replaces fabricate_scheduled_upgrade_row
# (the legacy daemon-down 'scheduled' synth) with the REAL register+schedule; the
# crash itself is ALREADY real (STATBUS_INJECT_AT at the product's inject points).

# arc_schedule_daemon_down <sha> — stop the upgrader, then schedule <sha> so
# the row sits in a persistent daemon-down 'scheduled' state (RunSchedule, 086),
# ready for `./sb install` to inline-dispatch. Mirrors the proven claim-without-
# notify daemon-down→schedule pattern. (register <sha> must have run first, with
# the daemon UP, so verifyArtifacts flipped docker_images_status='ready'.)
arc_schedule_daemon_down() {
    local sha="$1"
    echo ""
    echo "── stop the daemon + schedule ${sha:0:8} → persistent daemon-down 'scheduled' row ──"
    VM_EXEC systemctl --user stop "$(upgrade_unit_name)" 2>/dev/null || true
    local s
    s=$(VM_EXEC systemctl --user is-active "$(upgrade_unit_name)" 2>/dev/null | tr -d ' \r\n' || echo "inactive")
    [ "$s" != "active" ] || { echo "✗ daemon still active after stop — it could claim the row before ./sb install" >&2; exit 1; }
    VM_EXEC bash -c "cd ~/statbus && ./sb upgrade schedule $sha 2>&1 | tail -20"
    local st
    st=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade WHERE commit_sha = '$sha' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?")
    [ "$st" = "scheduled" ] || { echo "✗ expected B 'scheduled' (daemon down), got '$st'" >&2; exit 1; }
    echo "  ✓ daemon down + B 'scheduled' — the persistent row ./sb install will inline-dispatch"
}

# arc_install_dispatch_with_inject <inject_class> [budget_s] — run `./sb install`
# WITH STATBUS_INJECT_AT=<class> so the kill/stall fires at the REAL product inject
# point. Used for BOTH the inline-dispatch of a 'scheduled' row (it detects
# StateScheduledUpgrade → executeUpgrade) AND a recovery dispatch of a crashed-
# upgrade flag (it detects the flag → recoverFromFlag) — the inject fires whenever
# its site is reached on either path. The injected SIGKILL exits ~137; the caller
# asserts the REAL crash state (the flag is written by the real executeUpgrade — no
# synthetic crash-state). Fails loud only on a timeout (the inject never fired).
# Exposes the exit in the global ARC_DISPATCH_RC so a caller can BRANCH on it (e.g.
# rollback-kill's outcome A [forward-recovery completed, exit 0] vs outcome B [the
# rollback inject fired, exit 137]). The single-kill callers ignore it.
ARC_DISPATCH_RC=0
# ARC_DISPATCH_LOG — the VM-side file the last arc_install_dispatch_with_inject wrote
# its ./sb install stdout+stderr to, so callers can grep the product's OWN path
# markers (e.g. the STATBUS-017 in-process-recovery defer line).
ARC_DISPATCH_LOG="/tmp/arc-install-dispatch.out"
# arc_dispatch_log_has <substr> — echoes yes|no: did that captured output contain <substr>?
# PLAIN SUBSTRINGS ONLY — no double quotes or dollar signs in <substr>: the
# VM_EXEC transport misparses them (the sudo -i layer eats $, and nested double
# quotes break the bash -c). Pick a marker that stops BEFORE any quoted/rendered
# portion of the target line (see the STATBUS-017 defer-line callers).
arc_dispatch_log_has() {
    VM_EXEC bash -c "grep -qF \"$1\" ${ARC_DISPATCH_LOG} 2>/dev/null && echo yes || echo no" 2>/dev/null | tr -d ' \r\n' || echo "no"
}
arc_install_dispatch_with_inject() {
    local inject_class="$1" budget="${2:-${INSTALL_BUDGET_S:-900}}" kill_marker="${3:-}"
    # ONE-SHOT file-armed kill (doc-017 §1/§2, for the :389/:912 mid-migrate kills):
    # when a marker path is given, also set STATBUS_INJECT_KILL_AND_REMOVE_FILE so
    # KillHere fires IFF the marker exists, removing it BEFORE os.Exit → fires
    # EXACTLY ONCE. The arc creates the marker before the FIRST (kill) dispatch;
    # the SECOND (recovery) dispatch re-enters the same site with the marker GONE →
    # no re-kill → forward-recovery re-runs migrate → completed. The marker survives
    # ./sb install's internal syscall.Exec re-exec (a filesystem handle, not an
    # in-memory one-shot — inject.go EnvKillAndRemoveFile). Unset → persistent kill.
    local kill_env=""
    [ -z "$kill_marker" ] || kill_env="STATBUS_INJECT_KILL_AND_REMOVE_FILE=${kill_marker} "
    echo ""
    echo "── ./sb install dispatch with STATBUS_INJECT_AT=${inject_class}${kill_marker:+ (one-shot marker ${kill_marker})} (budget ${budget}s) ──"
    local rc=0
    harness_register_log arc-install-dispatch "$ARC_DISPATCH_LOG"
    # Capture the dispatch stdout+stderr to ARC_DISPATCH_LOG on the VM so callers can
    # grep the product's own path markers (e.g. the STATBUS-017 defer line that pins
    # in-process forward recovery); still streamed to the run log via the cat below.
    # Direct redirect (no pipe) keeps the install's OWN rc in $rc; fd 1 is inherited
    # across ./sb install's syscall.Exec re-exec, so the recovery-boot output lands too.
    VM_EXEC bash -c "cd ~/statbus && ${kill_env}STATBUS_INJECT_AT=${inject_class} STATBUS_MIN_DISK_GB=5 timeout ${budget} ./sb install --non-interactive --trust-github-user jhf > ${ARC_DISPATCH_LOG} 2>&1" || rc=$?
    VM_EXEC bash -c "cat ${ARC_DISPATCH_LOG} 2>/dev/null" || true
    # shellcheck disable=SC2034  # read cross-file by the arc scripts (e.g. rollback-kill)
    ARC_DISPATCH_RC="$rc"
    echo "  ./sb install (injected) exit: $rc (137 = injected SIGKILL semantics)"
    [ "$rc" != "124" ] || { echo "✗ ./sb install timed out (${budget}s) — STATBUS_INJECT_AT=${inject_class} never fired" >&2; exit 1; }
}

# ── STALL-DISPATCH (CAT-B / 5c, doc-016) — the 3rd driver variant ─────────────
# daemon-RUN: the systemd UNIT runs the upgrade under WatchdogSec=120s; a STALL
# (not a kill) is injected via a systemd DROPIN so the upgrade hangs > WatchdogSec.
# The load-bearing check is NRestarts stays bounded (the WATCHDOG=1 ticker keeps
# the unit alive across the stall → the upgrade COMPLETES, never SIGABRT).

# STATBUS-527: the ARC_UPGRADE_UNIT constant is retired — the box migrates from
# statbus-upgrade@ to statbus-upgrader@ mid-arc (the post-upgrade install moves
# it), so every read resolves the CURRENT name via upgrade_unit_name.

# arc_install_stall_dropin <inject_class> <release_file> — install a systemd USER
# dropin that arms the StallHere (Environment), then RESTART the unit so the
# already-running daemon PROCESS picks up the env (a daemon-reload alone does NOT
# change a running process's env — the env is read at start; executeUpgrade runs IN
# the daemon → it must have STATBUS_INJECT_AT). Touch the release file (arms the
# stall) before the restart. MUST run BEFORE scheduling B (the restart's startup-
# scan finds nothing → 098 doesn't pre-claim). Heredocs don't survive VM_EXEC's
# %q, so write the dropin script locally + upload + run (the legacy pattern).
arc_install_stall_dropin() {
    local inject_class="$1" release_file="$2" extra_env="${3:-}"
    # extra_env (optional): one additional `Environment=KEY=VALUE` line, e.g. the
    # transient-backoff arc arming STATBUS_RECOVERY_BACKOFF_BUDGET=60s so the recovery
    # boot's backoff exhausts in seconds. Empty (default) → the legacy two-line dropin.
    local extra_line=""
    [ -z "$extra_env" ] || extra_line="Environment=${extra_env}"
    echo ""
    echo "── install stall dropin (STATBUS_INJECT_AT=${inject_class}${extra_env:+, ${extra_env}}) + RESTART unit (arms env in the daemon process) ──"
    VM_EXEC systemctl --user stop "$(upgrade_unit_name)" 2>/dev/null || true
    local script
    script=$(mktemp /tmp/arc-stall-dropin-XXXXXX.sh)
    cat > "$script" << SCRIPT_EOF
#!/bin/bash
set -euo pipefail
DROPIN_DIR="\$HOME/.config/systemd/user/$(upgrade_unit_name).d"
mkdir -p "\$DROPIN_DIR"
cat > "\$DROPIN_DIR/inject.conf" << 'DROPIN_EOF'
[Service]
Environment=STATBUS_INJECT_AT=${inject_class}
Environment=STATBUS_INJECT_STALL_UNTIL_REMOVED_FILE=${release_file}
${extra_line}
DROPIN_EOF
touch ${release_file}
systemctl --user daemon-reload
SCRIPT_EOF
    chmod 644 "$script"
    upload_install_script_to_vm "$VM_NAME" "$script" /tmp/arc-stall-dropin.sh
    rm -f "$script"
    VM_EXEC bash /tmp/arc-stall-dropin.sh
    vm_start_unit "$(upgrade_unit_name)"   # RESTART-FOR-ENV: the daemon process now carries STATBUS_INJECT_AT
    echo "  ✓ dropin installed + unit restarted with the stall env (release file armed: ${release_file})"
}

# arc_nrestarts — the unit's systemd NRestarts counter (for the bounded-restart assert).
arc_nrestarts() {
    VM_EXEC systemctl --user show "$(upgrade_unit_name)" --property=NRestarts --value 2>/dev/null | tr -d ' \r\n' || echo "?"
}

# arc_wait_daemon_steady [budget_s] — the daemon is steady: at most ONE
# NRestarts increment over the whole observation window. Exactly one increment
# is legitimate: the rollback-complete path deliberately exits 75 once and
# systemd's Restart=always + RestartSec=30 lands that ONE designed restart
# whenever the arc happens to be looking (rc.10's adoption arc caught it inside
# a one-shot 5s pair at 04:34:01 — exactly 30s after 'Rollback to the previous
# version complete' at 04:33:31 — and misread the designed restart as a crash
# loop). A genuine crash loop has period RestartSec + failed-process runtime
# (~30-60s) and therefore increments at least twice within any 150s window —
# a stability-streak formulation can miss that cadence entirely (review
# finding: three unchanged 10s samples fit inside one loop period), so the
# discriminator is the increment COUNT, never consecutive-stable-samples.
# '?' transport reads are skipped, and a counter reset (unit re-creation)
# re-baselines without counting. An observation window with too few valid
# reads to judge (persistent SSH/systemctl failure) is an INFRA failure,
# never a pass: blind acceptance would certify stability nobody observed.
arc_wait_daemon_steady() {
    local budget="${1:-150}" first current increments=0 valid=0 deadline
    first=$(arc_nrestarts)
    [ "$first" != "?" ] && valid=$((valid + 1))
    deadline=$((SECONDS + budget))
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep 10
        current=$(arc_nrestarts)
        [ "$current" = "?" ] && continue
        valid=$((valid + 1))
        if [ "$first" = "?" ] || [ "$current" -lt "$first" ] 2>/dev/null; then
            first="$current"
            continue
        fi
        if [ "$current" -gt "$first" ] 2>/dev/null; then
            increments=$((increments + current - first))
            first="$current"
        fi
    done
    if [ "$valid" -lt 2 ]; then
        echo "  ⚠ arc_wait_daemon_steady: only $valid valid NRestarts read(s) in ${budget}s — INFRA error, no verdict possible" >&2
        return 1
    fi
    [ "$increments" -le 1 ]
}

arc_dump_ledger() {
    # Observation only (no assertion): every public.upgrade row's identity and
    # supersede fields plus the checkout's HEAD and tags, so a terminal-state
    # difference between backends can be traced to the row that caused it
    # (STATBUS-425 M3b: a B row went 'superseded' on LXD and stayed 'failed' on
    # Hetzner, and neither log showed A's row).
    local label=${1:-ledger}
    echo "── [LEDGER] $label ──"
    VM_EXEC bash -c "cd ~/statbus && git rev-parse HEAD && git tag --points-at HEAD | tr '\n' ' ' && echo && echo \"SELECT id, left(commit_sha,8) AS sha, state, release_status, commit_version, commit_tags, committed_at, superseded_at FROM public.upgrade ORDER BY id;\" | ./sb psql" 2>&1 || echo "  (could not read the ledger)"
}

# arc_record_installed_as_release — record the installed A (BASE_SHA) as a stable
# release, the outcome GitHub discovery gives when A carries a stable tag. An arc
# runs on an untagged commit, and whether discovery reached GitHub is outside its
# control, so the arc sets the outcome itself and its verdict is the same either
# way (jz84kz). Call it with the database up, before the upgrade is scheduled.
# commit_tags is emptied because discovery lowers release_status only on a row
# whose tags it prunes (service.go pruneDeletedTags).
arc_record_installed_as_release() {
    local recorded
    recorded=$(VM_EXEC bash -c "cd ~/statbus && echo \"UPDATE public.upgrade SET release_status = 'release', commit_tags = '{}' WHERE commit_sha = '$BASE_SHA' AND state = 'completed' RETURNING release_status;\" | ./sb psql -t -A -q" 2>/dev/null | tr -d ' \r\n' || echo "?")
    [ "$recorded" = "release" ] || { echo "✗ could not record the installed A (${BASE_SHA:0:8}) as a release, got '$recorded'" >&2; return 1; }
    echo "  ✓ installed A (${BASE_SHA:0:8}) is recorded as a stable release"
}

# arc_assert_failed_outlives_installed_release <sha> — the owner's rule of
# 2026-10-01 (upgrade_supersede_older): only a newer version supersedes a failed
# upgrade, and release_status never ranks. Reads the case the rule is about, A
# installed and a stable release, <sha> a newer commit, and asserts that <sha>
# is still 'failed'. Call it after an ./sb install that ran to completion: that
# install calls upgrade_supersede_older for A (install.go runInstallSupersede).
arc_assert_failed_outlives_installed_release() {
    local sha="$1" seen
    seen=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT concat_ws('/', a.state, a.release_status, CASE WHEN f.committed_at > a.committed_at THEN 'newer' ELSE 'not-newer' END, f.state) FROM public.upgrade AS a, public.upgrade AS f WHERE a.commit_sha = '$BASE_SHA' AND f.commit_sha = '$sha';\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?")
    [ "$seen" = "completed/release/newer/failed" ] || { echo "✗ expected installed A / its release status / the failed commit's age / its state = completed/release/newer/failed, got '$seen'" >&2; return 1; }
    echo "  ✓ the newer failed upgrade ${sha:0:8} stays 'failed' beside the installed stable release ${BASE_SHA:0:8}"
}

# arc_wait_unit_active <budget_s> [unit] [after_ts] — poll until the daemon
# unit reaches systemd state 'active' (sd_notify READY=1 observed) on a boot
# that STARTED after <after_ts> (a Postgres ::timestamptz-parseable string,
# e.g. rolled_back_at), or the budget expires.
# STATBUS-425 M3a (rc.16 arc c-rollback-resurrection, run 36468921894 /
# reproduced live on LXD): a rolled_back terminal write happens INSIDE the
# rollback pass, which then exits (RestartForceExitStatus=42 for the
# success path, or a plain non-zero TEMPFAIL exit after some rollback
# shapes) — systemd's RestartSec=30 auto-restart then re-runs the daemon,
# and THAT boot's own pre-READY=1 init (cli/internal/upgrade/service.go
# Service.Run: EnsureDBUp runs strictly BEFORE sdNotify("READY=1")) is what
# recreates the db container from whatever compose model the LAST swap left
# on disk. Any caller that reads container/db state at a FIXED moment after
# a terminal write (not gated on this) is racing that recreate — on Hetzner
# it landed mid-recreate ("database is shutting down"); on LXD, reproduced
# live, the SAME recreate fires about 40s after rolled_back, sometimes
# finishing before a slow local driver's own next query, sometimes not: a
# timing coincidence, not a discriminating check (AGENTS.md: no flaky
# tests — pin the mechanism). is-active=='active' is a reliable AFTER
# marker for BOTH backends because it requires READY=1, which the daemon
# source code guarantees follows EnsureDBUp — never race a fixed sleep or a
# single is-active sample instead (the first boot after ANY terminal write
# passes through 'activating (auto-restart)' for a real, non-zero interval;
# a bare one-shot check can sample inside that window and read false).
#
# STATBUS-425 M3b review round R1 (found by review, not live — a real gap
# nonetheless): a bare is-active=='active' sample can ALSO be satisfied by
# the OLD daemon process, which is still 'active' in the window between its
# own rolled_back write and its later os.Exit(75) — the unit does not leave
# 'active' until systemd actually reaps that process and restarts it, so a
# poll landing in that window (a real possibility: nothing bounds how soon
# after the terminal write this function is first called) would read
# 'active' from the PRE-rollback boot and return immediately, before the
# recreate-causing boot has even started — exactly the false-green shape
# this function exists to rule out. When <after_ts> is given, also read the
# unit's own ExecMainStartTimestamp (systemd's record of when THIS boot's
# main process actually started — reset on every restart, immune to the
# is-active string's own boot-identity ambiguity) and require it to be
# later than <after_ts>: this discriminates "the OLD boot is still active"
# from "a NEW boot, started after the fact we're waiting past, is active"
# using the same already-happened-fact comparison style as the caller's own
# .Created-vs-rolled_back_at check, not a second live race.
arc_wait_unit_active() {
    local budget="$1" unit="${2:-$(upgrade_unit_name)}" after_epoch="${3:-}"
    local start now elapsed state start_ts start_epoch after_epoch_int
    start=$(date +%s)
    while true; do
        now=$(date +%s); elapsed=$((now - start))
        # Budget is enforced HERE, before any branch that can `continue`
        # (STATBUS-425 M3b review C1): the old/unreadable/unparsable-boot
        # branches all loop back, so a check placed after them never ran.
        # The state is read first so the failure message reports it.
        state=$(VM_EXEC bash -c "systemctl --user is-active '$unit' 2>/dev/null || true" 2>/dev/null | tr -d ' \r\n')
        if [ "$elapsed" -ge "$budget" ] && ! { [ "$state" = "active" ] && [ -z "$after_epoch" ]; }; then
            echo "✗ $unit did not reach a post-rollback 'active' within ${budget}s (last observed: '$state')" >&2
            VM_EXEC systemctl --user status "$unit" --no-pager -l 2>/dev/null | tail -30 >&2 || true
            return 1
        fi
        if [ "$state" = "active" ]; then
            if [ -n "$after_epoch" ]; then
                # STATBUS-425 M3b (found live, real incident: the FIRST real
                # run through this comparison hung indefinitely, 800+s past
                # its own 90s budget with the budget check never firing):
                # the caller passes after_epoch as PLAIN EPOCH SECONDS (a
                # number, not a raw timestamp string) precisely because
                # psql_scalar's own `tr -d ' \r\n'` (every arc script's
                # copy) strips the internal space out of a raw timestamp
                # string before it ever reaches this function
                # ('2026-09-29 11:32:07...' becomes the unparseable
                # '2026-09-2911:32:07...'), which made the OLD version of
                # this comparison's ::timestamptz cast silently error
                # (stderr discarded) and $newer read empty forever — never
                # 't', never a hard failure either, an infinite loop. A
                # plain integer has no space to strip; read
                # ExecMainStartTimestamp on THIS side and convert it to
                # epoch too, inside the same query, so the whole comparison
                # is two numbers, never a re-parsed date string.
                start_ts=$(VM_EXEC systemctl --user show "$unit" --property=ExecMainStartTimestamp --value 2>/dev/null | tr -d '\r\n')
                if [ -z "$start_ts" ] || [ "$start_ts" = "n/a" ]; then
                    echo "  … $unit is active but ExecMainStartTimestamp is unreadable ('$start_ts') — waiting for a stable read (t+${elapsed}s)"
                    sleep 3
                    continue
                fi
                # STATBUS-425 M3b (found live, second real bug in this same
                # wait, first attempt after the epoch fix): the FIRST fix
                # still round-tripped start_ts (systemd's own format, e.g.
                # 'Tue 2026-09-29 12:20:25 UTC' — an internal-space string
                # again) through a fresh SQL string literal, nested three
                # layers deep (VM_EXEC -> sudo -i -u statbus bash -c ->
                # `echo ... | ./sb psql`) — genuinely produced an empty
                # \$newer on the very first live attempt (this function's
                # own new fail-loud path correctly caught it rather than
                # hanging again, but the root cause was still unfixed).
                # Convert start_ts to epoch on the REMOTE side directly via
                # `date -d` (GNU coreutils, present on every Ubuntu guest
                # this harness targets) instead of ever asking Postgres to
                # re-parse a systemd-formatted date string — the whole
                # comparison becomes two plain integers compared in bash,
                # no SQL round-trip needed for this step at all.
                start_epoch=$(VM_EXEC bash -c "date -d '$start_ts' +%s" 2>/dev/null | tr -d ' \r\n')
                if ! [[ "$start_epoch" =~ ^[0-9]+$ ]]; then
                    echo "  … $unit is active but ExecMainStartTimestamp ('$start_ts') did not convert to a valid epoch (got '$start_epoch') — waiting for a stable read (t+${elapsed}s)"
                    sleep 3
                    continue
                fi
                after_epoch_int=${after_epoch%%.*}
                if [ "$start_epoch" -gt "$after_epoch_int" ]; then
                    echo "  ✓ $unit active on a boot started ($start_ts, epoch $start_epoch) after epoch $after_epoch (t+${elapsed}s) — READY=1 observed on the POST-rollback boot, EnsureDBUp already completed this boot"
                    return 0
                fi
                echo "  … $unit is active but its current boot started at '$start_ts' (epoch $start_epoch), not after epoch $after_epoch — still the pre-rollback process; waiting for the restart (t+${elapsed}s)"
                sleep 3
                continue
            fi
            echo "  ✓ $unit active (t+${elapsed}s) — READY=1 observed, EnsureDBUp already completed this boot"
            return 0
        fi
        sleep 3
    done
}

# arc_wait_row_state <sha> <want_state> [budget_s] — poll public.upgrade for <sha>
# reaching <want_state>. When waiting for in_progress, a DIFFERENT terminal reached
# first ⟹ fail fast (the dispatch never engaged the stall / went straight through).
arc_wait_row_state() {
    local sha="$1" want="$2" budget="${3:-240}"
    local start now elapsed st
    start=$(date +%s)
    while true; do
        now=$(date +%s); elapsed=$((now - start))
        st=$(VM_EXEC bash -c "cd ~/statbus && echo \"SELECT $UPGRADE_ROW_STATE_SQL FROM public.upgrade WHERE commit_sha = '$sha' ORDER BY id DESC LIMIT 1;\" | ./sb psql -t -A" 2>/dev/null | tr -d ' \r\n' || echo "?")
        if [ "$st" = "$want" ]; then echo "  ✓ row ${sha:0:8} reached '$want' (t+${elapsed}s)"; return 0; fi
        if [ "$want" = "in_progress" ]; then
            case "$st" in
                completed|failed|rolled_back) echo "✗ row reached terminal '$st' before '$want' — dispatch did not engage (stall not armed?)" >&2; return 1 ;;
            esac
        fi
        if [ "$elapsed" -ge "$budget" ]; then
            echo "✗ row ${sha:0:8} did not reach '$want' within ${budget}s (last='$st')" >&2
            VM_EXEC bash -c "cd ~/statbus && echo 'SELECT id, state, error FROM public.upgrade ORDER BY id DESC LIMIT 5;' | ./sb psql" >&2 || true
            return 1
        fi
        sleep 5
    done
}

# ── arc_kill_confirmed <vm> <mode> [poll_budget_s] ───────────────────────────
# SIGKILL a target captured FRESH at kill time, then POLL until it is CONFIRMED
# gone. Returns 0 iff every targeted PID is dead; on a MISS (no live target at kill
# time, or still alive after the budget) it prints a loud diagnostic and returns 1.
#
# WHY THIS EXISTS (STATBUS-021 bug class — the U1 stale-PID kill miss). The old
# arcs captured the target PID into a variable EARLY (at stall-detection), but the
# exit-42 binary-swap handoff RESPAWNS the daemon (systemd restart → new MainPID)
# between capture and kill. The late SIGKILL then hit a dead PID ('No such process')
# → the kill was MISSED → and because the arc went on to RELEASE the stall anyway,
# the un-killed process finished the upgrade → a FALSE 'completed'. Capturing the
# PID FRESH here — inside this helper, at kill time — closes that window.
#
# Modes (each captures FRESH; that is the whole point — never a stale variable):
#   daemon-mainpid      the upgrader's CURRENT systemd MainPID (authoritative
#                       post-handoff PID — a stale variable is exactly the U1 bug).
#   install-parent      the `./sb install` process (foreground or background).
#   migrate-subprocess  the `/sb migrate up` child only (leaves the parent alive).
#   install-tree        install-parent + migrate-subprocess together.
#
# ★★ IRON RULE — EVERY CALLER MUST HONOUR THIS ★★
#   Never remove a release file / release a stall unless this returned 0. A missed
#   kill means the target respawned or vanished before we could confirm; releasing
#   after a miss lets the still-live process finish and manufactures a FALSE terminal
#   (the 'completed' that isn't — the exact U1 failure). The call site is ALWAYS:
#
#       arc_kill_confirmed "$VM_NAME" <mode> || exit 1     # aborts loudly on a miss
#       remove_release_file_in_vm "$VM_NAME" "$RELEASE_FILE"   # ONLY reached on a confirmed kill
#
arc_kill_confirmed() {
    # shellcheck disable=SC2034  # vm kept for call-site signature parity (like pgrep_upgrade_service_parent); VM_EXEC targets the global VM_NAME
    local vm="$1" mode="$2" budget="${3:-30}"
    local pids=""
    case "$mode" in
        daemon-mainpid)
            local mp
            mp=$(VM_EXEC systemctl --user show "$(upgrade_unit_name)" --property=MainPID --value 2>/dev/null | tr -d ' \r\n' || echo "0")
            { [ -n "$mp" ] && [ "$mp" != "0" ]; } && pids="$mp"
            ;;
        install-parent)
            pids=$(VM_EXEC bash -c "pgrep -nf '[/]sb install' 2>/dev/null | head -1 || true" 2>/dev/null | tr -d ' \r\n')
            ;;
        migrate-subprocess)
            pids=$(VM_EXEC bash -c "pgrep -nf '[/]sb migrate up' 2>/dev/null | head -1 || true" 2>/dev/null | tr -d ' \r\n')
            ;;
        install-tree)
            local ip mp
            ip=$(VM_EXEC bash -c "pgrep -nf '[/]sb install' 2>/dev/null | head -1 || true" 2>/dev/null | tr -d ' \r\n')
            mp=$(VM_EXEC bash -c "pgrep -nf '[/]sb migrate up' 2>/dev/null | head -1 || true" 2>/dev/null | tr -d ' \r\n')
            pids=$(printf '%s\n%s\n' "$ip" "$mp" | grep -E '^[0-9]+$' | sort -u | tr '\n' ' ')
            ;;
        *)
            echo "✗ arc_kill_confirmed: unknown mode '$mode' (want daemon-mainpid|install-parent|migrate-subprocess|install-tree)" >&2
            return 1 ;;
    esac
    pids=$(echo "$pids" | tr '\n' ' ' | tr -s ' ' | sed 's/^ *//;s/ *$//')
    if [ -z "$pids" ]; then
        echo "✗ arc_kill_confirmed($mode): NO live target PID at kill time — the kill window was MISSED (target respawned/vanished). ABORT: releasing now would manufacture a false terminal (STATBUS-021)." >&2
        return 1
    fi
    echo "  arc_kill_confirmed($mode): SIGKILL fresh PID(s): $pids"
    VM_EXEC bash -c "kill -9 $pids 2>/dev/null || true"
    local start elapsed alive
    start=$(date +%s)
    while true; do
        # PROBES OBSERVE, ASSERTS JUDGE (STATBUS-143): the remote for-loop's exit is
        # the LAST kill -0's status, which is NON-ZERO exactly when all target PIDs
        # are gone — the SUCCESS case. The trailing `; true` decouples the loop's
        # exit from that status so this probe always exits 0 and `alive` reflects the
        # real output (empty ⇒ all gone), never a spurious errexit inside $(). Works
        # today only because every caller invokes arc_kill_confirmed in a `|| exit 1`
        # context (set -e suppressed); the safe terminal makes it correct regardless.
        alive=$(VM_EXEC bash -c "for p in $pids; do kill -0 \$p 2>/dev/null && printf '%s ' \$p; done; true" 2>/dev/null | tr -d '\r' | sed 's/ *$//')
        [ -z "$alive" ] && { echo "  ✓ kill CONFIRMED — target PID(s) gone: $pids"; return 0; }
        elapsed=$(( $(date +%s) - start ))
        if [ "$elapsed" -ge "$budget" ]; then
            echo "✗ arc_kill_confirmed($mode): PID(s) STILL ALIVE after ${budget}s: $alive — kill NOT confirmed. ABORT." >&2
            return 1
        fi
        sleep 2
    done
}
