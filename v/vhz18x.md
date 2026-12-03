---
id: vhz18x
title: "Shipped rows a user already edited become custom before the guard locks them"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzvs"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-03T04:35"
---

## Goal
On upgrade, a shipped row a user edited becomes custom; the shipped row returns as shipped, disabled, or goes if not a factory code.

## Purpose
Owner 2026-12-02: Morocco renamed shipped rows in place (unit sizes GE/TPE/PE/ME, data sources DCN/DGI/MCI); the guard would lock their own content and reset to factory defaults would be refused.

## Principle
Forward migration, deterministic; a person's content is never lost or overwritten and every reference follows it (the edited row turns custom, or with an existing custom row of that code references move there); afterwards each shipped row equals its factory row except enabled, so the shipped-rows guard holds.

## Details
Scope (owner 2026-12-02 17:09): only what a client could edit through the app. Admin editors that update a row in place, shipped or not (code, name, enabled): unit_size, data_source, status (/admin/unit-size, data-sources, status: update-*.ts .update(validatedFields.data)). Getting started uploads (sector, legal_form, activity_category custom codes, regions, country) only add custom rows and disable shipped ones (admin.prepare_*_custom, *_custom_only_upsert ON CONFLICT (code, custom)), so they never changed shipped content: not in scope. Lists no page edits (foreign_participation, legal_rel_type, legal_reorg_type, power_group_type, person_role, tag): not in scope; admin pages for them are hvr9fk. Import definitions: e334k3. Other admin editors (external_ident_type, stat_definition, activity_category_standard) edit tables without a custom column: not this guard. Factory tables exist for all three in-scope tables (public.unit_size_factory_default, data_source_factory_default, status_factory_default). Repair per in-scope table, for each shipped row (custom false) differing from its factory row: the client's content becomes a custom row (or an existing custom row with that code is used), every reference to the edited row moves to that custom row, the shipped row returns to its factory values and disabled; a factory code with no shipped row returns disabled. public.reset is SECURITY INVOKER and must restore shipped rows as an admin. Morocco 2026-12-02 screenshots: unit_size GE, TPE, PE, ME; data_source MCI, Base2014, DCN, DGI, CNSS2014, CNSS (status not shown).

## Depends on

## Acceptance
- [x] A SQL test plants an edited shipped unit_size and data_source row, runs the migration, and finds the edited content as a custom row with the same id and the factory row back as shipped and disabled
- [x] In that test, reset to factory defaults run as an admin user succeeds
- [ ] ~~Released before or with the guard: the RC that carries ca83b676d carries this~~ (not relevant: Restated: names the guard commit, hibiscus, 2026-12-02)
- [x] A SQL test plants an edited shipped status row (code and name, and name only) and an overlap with an existing custom status row, and finds the same end state as for unit_size and data_source
- [x] Released with the guard: the RC that carries the shipped-rows guard (commit ca83b676d, task f2sp06) carries this repair

## Notes

Delegated 2026-12-02 17:23 to parrot in statbus_b (owner: delegate so hibiscus stays in dialogue). Design notes for the build: (1) the edited shipped row keeps its id and becomes custom (UPDATE custom=true), so every reference (14 FKs: legal_unit, establishment, power_group, activity, contact, location, person_for_unit, stat_for_unit, import_definition, all ON UPDATE NO ACTION) keeps pointing at the client's content without touching temporal tables; then the factory row is inserted back as shipped, disabled. (2) Overlap: when a custom row with the same code already exists, (code, custom) and (enabled, code) are unique, so the edited row cannot also become custom with that code: references to the edited row move to the existing custom row (sql_saga tables: update id columns as postgres; check what statistical_unit derives), and the edited row then returns to its factory values, disabled. (3) Unique indexes per table: (code, custom), (enabled, code), (code) WHERE enabled; status also priority WHERE enabled and one assigned_by_default WHERE enabled: insert the restored factory row disabled. (4) A factory code with no shipped row: insert it disabled. (5) public.reset is SECURITY INVOKER: run as admin_user its UPDATE/INSERT of shipped rows is refused by admin.shipped_row_guard; make it work for an admin (e.g. SECURITY DEFINER with search_path, granted to admin_user only) and test it. Probes: tmp/vhz18x-probe*.txt in statbus_test.


Built in 2e3d1f706. admin.shipped_rows_edited_become_custom(regclass) per table: edited shipped row (any factory column differs or code not in factory) -> custom=true keeping id. Overlap (custom row with that code exists): every FK column referencing the table (found via pg_constraint, incl. sql_saga temporal legal_unit/establishment/activity/... and import_definition) is UPDATEd as postgres over all periods; no temporal splitting needed since the value changes for the whole history; worker.log_base_change triggers enqueue collect_changes so statistical_unit rederives (451.6 shows units keep the client's codes). The custom row is enabled if the edited row was; edited row steps aside under code||'#vhz18x', then returns to factory values disabled (or is deleted when its code is no factory code). Missing factory codes insert disabled. reset: SECURITY DEFINER, search_path public,pg_temp, EXECUTE admin_user only (registered in 008); before deleting custom data sources it points shipped import_definitions back at the shipped data source (same code, else mode default nlr/census/survey) since they may now reference a client's custom source. Test 451 red on master (function missing: tmp/test-451-red.out) green after. 142 now resets as admin. 304/307 fail on master without this change too (tmp/test-vhz18x-304-307-master.log).
check 1: test/sql/451 (2e3d1f706): planted edited code/name/overlap/untouched on unit_size, data_source, status with LUs and ESs; 451.3 units show same content, 451.4 edited rows custom with same id, shipped back disabled, 451.5 shipped==factory
check 2: 451.8 reset(true,'customisation') as test.admin succeeds and restores factory rows; 142 now runs resets as admin; 451.9 regular user denied
landed 2e3d1f7 on master 2026-12-02: db: shipped rows a user edited before the guard become custom; reset runs as an…
CI 2e3d1f706: Harness Selftest success, app build & lint success, Go Test in progress; Fast Tests superseded by newer master push 6fdae69f9 (which contains this commit). Check 3 awaits cutting v2026.12.2-rc.02 from master >= 2e3d1f706.
check 4: 451 plants status active renamed (name only, Actif), shipped 'closed' (code not in factory), passive overlap with existing custom passive; 451.4/451.5 same end state as unit_size/data_source


Review (hibiscus 18:17): accepted. Correction to the worker's report: 6fdae69f9 is on feat/k8s-prototype, not master; Fast Tests for 2e3d1f706 runs after its Images run. 304/307 failing in statbus_b is that slot's db image (statbus-db:0e2468ca, sql_saga 1.15; master pins 1.16), not this change. Known limit by design: a name-only edit of a shipped row that was disabled becomes a disabled custom row with the factory code, and the factory row is not re-inserted (the (enabled, code) key); reset to factory defaults restores it.
check 1: test 451 at 2e3d1f706 (red on master: function missing, statbus_b tmp/test-451-red.out; green after): 451.1-451.4 plant edited unit_size (sml->PE, tny 'TPE') and data_source (nlr->DCN, ntr 'DGI'), run the repair; 451.3 every unit shows what it did before (no rows), 451.4 edited content is custom with its old id, 451.5 every shipped row equals its factory row
check 2: test 451 at 2e3d1f706 (red on master: function missing, statbus_b tmp/test-451-red.out; green after): 451.8 public.reset run as test.admin@statbus.org restores the shipped rows enabled; 142 also resets as test.admin
check 4: test 451 at 2e3d1f706 (red on master: function missing, statbus_b tmp/test-451-red.out; green after): status edited by code ('closed', no factory code) and by name only (active 'Actif'), overlap passive 'Inactif' with an existing custom row; 451.3 units keep their status, 451.6 statistical_unit shows the client's codes, 451.7 a second run changes nothing
End-to-end on statbus_test (hibiscus 18:34): planted as postgres lrg->GE 'Grande entreprise', tny name 'TPE', nlr->DCN, active name 'Actif' (2 190 793 legal units), then ./sb migrate up to 20261202173102 (6 s). Result: GE, TPE, DCN, Actif are custom with their ids, all 2 190 793 units still show Actif; shipped lrg, tny, nlr, active returned disabled with factory values; shipped-vs-factory diff empty. As admin_user: UPDATE of shipped med's name refused by admin.shipped_row_guard, UPDATE of custom GE accepted. tmp/vhz18x-e2e-{plant,after}.{sql,out}
check 5: v2026.12.2-rc.04 (d10e913d6) carries the guard ca83b676d and this repair; its release ladder passed (orchestrator 47027099684: smoke, dev canary, fleet 29/29, arcs 39/39)
## History
- 2026-12-02T17:24 todo -> doing/active (take)
- 2026-12-02T18:18 doing/active -> doing/waiting (wait)
- 2026-12-02T18:35 handed to rabbit: lizard's session went silent (last seen 2026-12-01 10:33)
- 2026-12-03T04:35 doing/waiting -> done (done); was doing_since: 2026-12-02T17:24; waiting_asked_by: hibiscus; waiting_on: rc.02 carrying 2e3d1f706 with the guard ca83b676d; waiting_since: 2026-12-02T18:18
