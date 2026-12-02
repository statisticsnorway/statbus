---
id: mfsh20
title: "Identifier types validate values by regular expression, with exemptions"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T21:27"
---

## Goal
A regular identifier value passes its type's regular expression, unless the stored value carries a recorded exemption.

## Purpose
Owner 2026-12-02: identifiers arrive malformed, and a wrong number creates a wrong unit. Old registers also hold numbers issued before today's rules (e.g. 5-digit numbers where 9 digits are now required) that must stay.

## Principle
Delivery 1 of 3 (owner 2026-12-02): regular expressions, exemptions and the admin UI. Check functions are delivery 2, hierarchical validation delivery 3 (own tasks). 1. The rule belongs to the type (regular shape) and is checked in import analysis and when a person edits an identifier. A failing value is an error on that row, in that identifier's column, with the type's message. 2. The expression is stored as written, with the type's error message. The admin page offers simple forms that write it (digits exactly N: ^[0-9]{N}$; digits N to M) and shows those as the form again. Anything else is shown as a custom expression, with an interactive helper (reused open source JavaScript) that explains it, opened by Custom. Pass/fail of sample values in the tester comes from the database, so what the admin sees is what import does (PostgreSQL's regex flavour differs from JavaScript's). No general expression parser. Regular expressions are chosen because the database runs them fast, set-based. 3. A new value must always pass. A stored value that fails stays only with an exemption on that identifier: who, when, why. An exempted value can still be imported unchanged. 4. Setting or tightening a rule shows the admin the stored values that would fail, and the admin confirms before the rule takes effect; confirming records their exemptions with the reason 'present before the rule of <date>'. The type's admin page lists exemptions. 5. Overriding a rule for a new value during an import is out of scope: it belongs with the owner's open question of editing the import data table.

## Details
external_ident_type today: code, name, shape (regular/hierarchical), labels, description, priority, enabled; no validation. Analysis: import.analyse_external_idents. Example: Norwegian organisation number, digits exactly 9 plus mod 11 (weights 3 2 7 6 5 4 3 2): 123456785 passes, 123456789 fails 'tax_ident: last digit is not a valid check digit'. Custom: ^[A-Z]{2}[0-9]{6}$ shown as written. Exemption example: rule set to 9 digits with 5-digit numbers stored; admin sees them, confirms, they are exempted; a new 5-digit number is refused; an exempted unit imports again unchanged. Hierarchical types: the rule applies to the full value; open whether per label.

## Depends on

## Acceptance
- [ ] ~~SQL test: an import with values passing, failing the expression and failing the check function gives errors with the type's messages in the identifier's column; red on master~~ (not relevant: replaced by a regex-only check; the check function part moved to delivery 2, hibiscus, 2026-12-02)
- [x] SQL test: setting a rule lists the stored failing values without applying; confirming records their exemptions; a new failing value is refused and an exempted one imports unchanged
- [ ] ~~An installation-written function in the check schema with the fixed signature is listed on the admin page and run by import analysis, and survives an upgrade~~ (not relevant: check functions moved to delivery 2, its own task, hibiscus, 2026-12-02)
- [x] The admin page writes and recognises the simple forms, shows custom expressions in the tester, and the tester's results match import analysis for the same samples; checked in Chromium and Firefox
- [x] SQL test: an import with values passing and failing the type's expression gives errors with the type's message in the identifier's column; red on master
- [x] A large import with a rule set is measured against the same import without one; the cost is recorded
- [x] A person editing an identifier to a value failing its type's expression is refused with the type's message; an exemption records who, when and why and is listed on the type's admin page

## Notes


Delegated 2026-12-02 20:21 to stallion in statbus_b.
stallion 20:21: design sent to hibiscus (tables/columns, external_ident_value_error, ident_check schema + discovery, exemptions keyed by type+value, preview/apply confirm RPCs, trigger + analyse_external_idents, regulex MIT). Waiting for go before building.
Stallion's design 20:21 (summary): external_ident_type gains value_expression, check_function, rule_message, rule_since; one function public.external_ident_value_error(type_id, value) used by import analysis, the edit guard and the admin tester; schema ident_check with shipped mod11 and luhn, installation functions discovered from pg_proc there, kept by upgrade and reset; exemptions in public.external_ident_exemption keyed by (type, value), unique per type like the identifier itself; preview RPC then apply RPC with the confirmed count; BEFORE trigger on external_ident as last guard; regulex (MIT) or regexp-tree (MIT) only explains, the database decides. Hibiscus review points: store the check function by name (text, validated) rather than regprocedure, since dropping an installation function leaves a dangling oid; measure the row guard on a large import (dynamic EXECUTE per row). Presented to owner.
stallion: delivery 1 landed f31ae8419 (migration 20261202203858, test 459, admin page, e2e identifier-type-value-rule.spec.ts, doc/external-identifiers.md 'Value Rules'). Red on master: test 459 calls external_ident_type_rule_test/preview/apply and the type's value_expression, none of which exist on master (first statement errors). Green: 459 passes; fast suite 144/148 then 002/008/015/016 expected outputs regenerated for the new table/columns, all green after rebase onto hzxry8. Import: tax_ident '^[0-9]{9}$', stat_ident custom '^[A-Z]{2}[0-9]{6}$' with own message; failing rows error in tax_ident_raw / stat_ident_raw with the type's message, exempted 45901 imported unchanged (name updated), new 45905 refused. Preview listed 45901/45902 without changing anything; direct UPDATE refused; apply with count 1 refused, with 2 exempted both 'present before the rule of <today>' by test.admin; person UPDATE to 45999 refused. Performance (slot db, 50k legal units via legal_unit_source_dates): no rule 46.3 s / 43.7 s, rule ^[0-9]{9}$ 43.7 s / 44.1 s: no measurable difference (analysis set-based, inlined SQL function; guard is one statement-level check, skipped while no type has a rule). Browser: identifier-type-value-rule.spec.ts passes in Chromium and Firefox (digits exactly 9 writes ^[0-9]{9}$; custom explained via regexp-tree; [[:digit:]] shows 'cannot explain this part'; each tester sample equals the DB rule_test result; digits 5 to 9 applied, reopened as the 5-9 form). Check functions (4h2hht) and hierarchical (n3qshe) not built.
landed f31ae84 on master 2026-12-02: db, app: identifier types validate their values by regular expression, with…
stallion: CI on f31ae8419 all green (Fast Tests exercised-sha=f31ae841, app build & lint, Go Test, Images, Harness Selftest).
check 2: Test 459 (f31ae8419): preview lists stored failing values without applying; direct update refused; wrong confirmed count refused; apply exempts with 'present before the rule of <date>'; new 5-digit 45905 refused; exempted 45901 reimports
check 4: Admin rule editor: digits exactly N / N to M written and recognised; custom explained by regexp-tree, 'cannot explain this part' for PostgreSQL-only; tester pass/fail from external_ident_value_error, the same function import analysis uses; e2e identifier-type-value-rule.spec.ts Chromium+Firefox
check 5: Test 459: import errors in the identifier's column (tax_ident_raw) with the type's message; red before (no rule columns), green on f31ae8419
check 6: 50k legal units: no rule 46.3/43.7 s, with ^[0-9]{9}$ 43.7/44.1 s: no measurable difference
check 7: Test 459: person edit to a failing value refused with the type's message; exemptions record who, when, why and are listed on the type's admin page
## History
- 2026-12-02T20:20 todo -> doing/active (take with pprqev)
- 2026-12-02T21:27 doing/active -> doing/review (review: hibiscus ticked the last own check)
- 2026-12-02T21:27 review 1 delivered to rabbit (session_rabbit_1788255452439_e2c96135756f0328)
- 2026-12-02T21:27 doing/review -> done (done); was doing_since: 2026-12-02T20:20; doing_with: pprqev; review_by: rabbit; review_since: 2026-12-02T21:27
