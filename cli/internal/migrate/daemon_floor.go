package migrate

// STATBUS-145 slice 1 — the DAEMON SCHEMA FLOOR substrate (zero behavior change).
//
// The floor is the migration version the upgrader's schema must reach for
// the daemon ITSELF to operate — query public.upgrade, read the observed state
// from db.migration, sync public.system_info, and run the release-supersede
// bookkeeping — BEFORE any upgrade's real migration delta applies. Under the
// STATBUS-145 redesign (slice 2) the two boot sites catch the schema up only to
// THIS floor with `migrate up --to DaemonSchemaFloor`; the full delta then runs
// exactly once inside the guarded applyNewSbUpgrading pipeline step. This file only
// DECLARES the floor + the relation set the bump guard enforces — it changes no
// boot behavior on its own.
//
// DECIDED (architect, over build-time ldflags derivation): a checked-in const +
// a mechanical bump-guard test. A deterministic binary and a reviewable diff beat
// build-step magic, and the guard (daemon_floor_test.go) makes forgetting to bump
// the floor impossible: any migration NEWER than the floor that touches a daemon
// relation fails the test until the floor is bumped in the same commit.
//
// VALUE: today 20260923084454 (the upgrade-candidate calendar-version
// ordering migration). This is an acknowledged guard false positive: the
// migration replaces public.upgrade_supersede_older and reads public.upgrade
// plus public.release_status_type, but it does not change the shape of any
// daemon relation. The mechanical guard still requires the explicit floor
// review and bump.
//
// Prior value: 20260921223349 (the box-level serving-tree convergence
// obligation). The daemon's claim and crash-recovery SQL reads and writes
// public.upgrade.tree_convergence_required, so boot must include the column.
// The claim still explicitly tolerates a predecessor schema during the narrow
// binary-before-floor transition, but that compatibility boundary is not a
// substitute for declaring the schema the steady-state daemon requires.
//
// Prior value: 20260907120000 (STATBUS-347's rollback_finish_pending_at
// column), retimestamped after STATBUS-349 so full replay and incrementally
// migrated databases assign the same public.upgrade column order. The daemon
// reads and writes this column, so the boot schema had to include it.
//
// Prior value: 20260906173739 (STATBUS-349's public.upgrade.failure_code
// column), bumped from 20260904111126 in the same change set that landed it.
// The daemon writes and reads this column, so the boot schema had to include it.
//
// Prior value: 20260904111126 (STATBUS-355's public.running_identity read
// model), bumped from 20260901212308 in the same commit that lands it. This is
// an acknowledged guard false positive: the new function's SQL reads
// public.upgrade and returns public.release_status_type, but no daemon Go query
// calls the function and neither guarded relation changes shape. Raising the
// floor is still the mechanically required, reviewable acknowledgement rather
// than teaching the guard to infer whether a relation reference sits inside a
// function that the daemon itself never calls.
//
// Prior value: 20260901212308 (STATBUS-347's one-RC sequencing migration),
// kept at the last released migration while that candidate used the
// schema-independent rollback-finishing prefix.
//
// Prior value: 20260831124944 (STATBUS-308/STATBUS-326's COMMENT ON TABLE
// public.system_info, documenting that the upgrader and the install verb
// write their own keys over a superuser connection that bypasses RLS), bumped
// from 20260828225222 in the same commit that landed it. THIS BUMP IS AN
// ACKNOWLEDGED FALSE POSITIVE — the King's ruling on STATBUS-326 (2026-08-31):
// teaching the guard to ignore comment-only statements requires semantically
// analyzing SQL, which is a hack, so the sibling guard-exemption ticket was
// killed and the guard stays exactly as it is. A COMMENT ON TABLE changes
// nothing any daemon query reads, so the daemon operates identically at this
// floor as at the one before it — the bump is honest paperwork, not a real
// schema dependency, and is taken deliberately rather than smuggling a guard
// edit into a documentation unit.
//
// Prior value: 20260828225222 (STATBUS-304's forward repair for tag-object-SHA
// pollution on the rc.14/rc.15 rows), bumped from 20260712024457 in the same
// commit that landed it. The repair migration touches public.upgrade — two
// guarded UPDATEs correcting commit_sha on rows matching the exact documented
// defect shape, plus a NOTICE — so the bump guard forced this floor
// re-decision. It is a pure DATA correction: no column added, removed,
// renamed, or retyped, and no trigger/function change, so every daemon query
// against public.upgrade resolves identically at the raised floor. Nothing is
// above the floor again, so the boot-to-floor form (slice 2) is once more a
// no-op vs boot-to-HEAD.
//
// Prior value: 20260712024457 (the STATBUS-160 upgrade_block_terminal_resurrection
// BEFORE-UPDATE trigger on public.upgrade), bumped from 20260711201432 in the same
// commit that added it. The trigger migration touches public.upgrade, so the bump
// guard forced that floor re-decision — same reasoning and approved precedent as the
// STATBUS-154 bump before it. It only ADDED a guard (a BEFORE UPDATE trigger + its
// function) that raises on the terminal→completed transition; no daemon query lost
// a column, and no legitimate daemon write performs that transition (pipeline
// completions are in_progress→completed), so the daemon operated cleanly at that
// floor too.
// STATBUS-347's original timestamp was retired because the migration entered
// the tree after STATBUS-349 and therefore sorted differently
// on full replay than on incremental databases. Its replacement above the 349
// migration is now the floor because the daemon requires the column.
//
// 20261001163000 (STATBUS-435 version-first supersession): the migration
// replaces upgrade_supersede_older's body, dropping the release_status tier
// term. The daemon only ever CALLS the procedure (via upgrade_schedule); it
// embeds no ranking logic of its own, so an old daemon against the new body
// simply gets the corrected ledger classification — no daemon query or write
// shape changes. The floor moves so the guard stops flagging this migration;
// the re-decision is this paragraph, per the guard's contract.
//
// 20261006132000 (STATBUS-452 exact release identity): the read-only RPC
// references public.upgrade and public.release_status_type without changing
// their shape or the daemon's SQL. As with running_identity above, advance the
// reviewed floor rather than exempting this guarded relation footprint.
//
// 20261015131116 (STATBUS-509): COMMENT ON COLUMN public.upgrade.scheduled_at
// and .completed_at, stating what each records. Comment-only, the same
// acknowledged false positive as the system_info comment above: no daemon
// query or write changes shape.
//
// 20261027221500 (STATBUS-533): DELETE FROM db.migration of the four retired
// pure extension-update migration rows, whose files are deleted in the same
// change. No daemon relation changes shape — db.migration keeps its columns —
// but the bump is NOT mere paperwork this time: the daemon's observed-state
// read (MAX(version), the Behind/AtNew verdict) compares db.migration against
// the on-disk files, so a box that boots a new binary WITHOUT this migration
// would read its own ledger as ahead-of-disk. Booting to this floor first
// keeps the daemon's comparison coherent during the transition.
//
// 20261118041918 (hzyejk, STATBUS-607): DROP COLUMN public.upgrade.release_url.
// No daemon query reads or writes the column (no released sb since a594a1745,
// 2026-03-27, mentions it; every row had it NULL), and the daemon's
// RETURNING to_jsonb(upgrade.*) decodes into structs without that key, so the
// daemon operates identically on either side of the drop. The floor moves so
// the guard stops flagging this migration; the re-decision is this paragraph.
//
// 20261201232231 (68sey5): CREATE FUNCTION public.scheduled_by(public.upgrade),
// a read-only computed column the upgrades page selects. It reads
// public.upgrade_state_log and changes no relation's shape; no daemon query
// reads or writes it. The same acknowledged false positive as release_status's
// RPC above; the floor moves so the guard stops flagging it.
//
// 20261204174254 (13jcq7): upgrade_state_log_capture records the upgrade
// service's own changes as upgrade-service, and CREATE FUNCTION
// public.completed_by(public.upgrade), a read-only computed column like
// scheduled_by. No relation changes shape and no daemon query reads either;
// the same acknowledged false positive, so the floor moves.
const DaemonSchemaFloor int64 = 20261204174254

// DaemonRelationNames is the schema surface the daemon's OWN SQL touches — the
// set whose shape the floor must satisfy. The bump guard flags any migration
// above DaemonSchemaFloor that references one of these, forcing a floor review.
//
// SCOPE RULE (architect): the floor set is the daemon binary's ENTIRE SQL
// surface across the whole cli/internal/upgrade package — NOT just the boot +
// recovery path. Under STATBUS-145 the alive-idle states (a parked upgrade, the
// STATBUS-144 flagless exit-20 continue) run the FULL main loop — discover, claim,
// supersede, retention — at floor schema, so every daemon query must resolve
// there. The completeness sweep test (upgrade pkg) enforces this mechanically:
// every schema-qualified identifier in the package's non-test .go must be in this
// set or a named exclusion, so "enumerated from one file" cannot recur.
//
// Schema-qualified so the bump guard's word-boundary match is exact (e.g.
// `public.upgrade` does not match `public.upgrade_supersede_older`, listed
// separately).
//
//   - public.upgrade            — the upgrade ledger: claim, state writes, and the
//     read/write sites; the floor migration adds its
//     recovery-park columns.
//   - db.migration              — the observed-state read (MAX(version), the
//     Behind/AtNew verdict, service.go:2463).
//   - public.system_info        — config sync + self_update_error (service.go:2987/
//     3005/3617/7361, progress.go).
//   - public.release_status_type       — enum cast in upgrade INSERT/UPDATE
//     (service.go:3428/3540/3677, github.go).
//   - public.release_builds_status_type — the sibling release-build status enum.
//   - public.upgrade_supersede_older             — CALLed in discover (service.go:3019).
//   - public.upgrade_supersede_completed_prereleases — CALLed in discover (:3036).
//   - public.upgrade_schedule        — SELECTed by both daemon schedule doors.
//   - public.upgrade_retention_plan   — set-returning fn, SELECTed in retention
//     (exec.go:980).
//   - public.upgrade_retention_apply  — CALLed in retention (exec.go:1020).
//
// EXCLUSIONS (why NOT in the set — the architect's self-consistency principle):
// the floor schema is INTERNALLY SELF-CONSISTENT — floor-era triggers fire on
// floor-era tables — so the floor guards ONLY against a daemon-SQL-vs-schema
// mismatch, i.e. the daemon's Go referencing a relation the floor schema lacks.
// Objects the daemon's Go never SQL-references are therefore out of scope:
// public.upgrade_retention_caps (zero Go refs), the trigger functions
// upgrade_block_obsolete_pending / upgrade_reap_ancestors_of_completed (appear
// only in a comment at service.go:3933), and public.docker_images_status_type
// (doc-comment-only at image_claim_gate.go:13 — the daemon never casts to it
// qualified in SQL). See the completeness sweep test's named-exclusion list.
var DaemonRelationNames = []string{
	"public.upgrade",
	"db.migration",
	"public.system_info",
	"public.release_status_type",
	"public.release_builds_status_type",
	"public.upgrade_supersede_older",
	"public.upgrade_supersede_completed_prereleases",
	"public.upgrade_schedule",
	"public.upgrade_retention_plan",
	"public.upgrade_retention_apply",
}
