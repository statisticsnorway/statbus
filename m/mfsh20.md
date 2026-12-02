---
id: mfsh20
title: "Identifier types validate their values: expression, check function, exemptions"
state: "doing"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzx"
created: 2026-12-02
updated: 2026-12-02
doing_with: "pprqev"
doing_since: "2026-12-02T20:20"
stage: "active"
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
---

## Goal
Identifier values pass their type's regular expression and check function, unless the stored value carries a recorded exemption.

## Purpose
Owner 2026-12-02: identifiers arrive malformed, and a wrong number creates a wrong unit. Old registers also hold numbers issued before today's rules (e.g. 5-digit numbers where 9 digits are now required) that must stay.

## Principle
1. The rule belongs to the type and is checked in import analysis and when a person edits an identifier. A failing value is an error on that row, in that identifier's column, with the type's message. 2. The expression is stored as written. The admin page offers simple forms that write it (digits exactly N: ^[0-9]{N}$; digits N to M) and shows those as the form again. Anything else is shown as a custom expression, with an interactive tester (a reused open source JavaScript regex helper that explains the expression). The tester's pass/fail on sample values comes from the database, so what the admin sees is what import does (PostgreSQL's regex flavour differs from JavaScript's). No general expression parser. 3. A check function has one fixed signature, (value text) returns text: null when valid, an error message when not. StatBus ships standard ones (mod 11, Luhn) in one schema, e.g. ident_check. An installation adds its own by creating a function with that signature there; the guide explains how; the admin page lists the functions it finds there; upgrade and reset keep installation functions. Import analysis runs the expression, then the function. 4. A new value must always pass. A stored value that fails stays only with an exemption on that identifier: who, when, why. An exempted value can still be imported unchanged. 5. Setting or tightening a rule shows the admin the stored values that would fail, and the admin confirms before the rule takes effect; confirming records their exemptions with the reason 'present before the rule of <date>'. The type's admin page lists exemptions. 6. Overriding a rule for a new value during an import is out of scope: it belongs with the owner's open question of editing the import data table.

## Details
external_ident_type today: code, name, shape (regular/hierarchical), labels, description, priority, enabled; no validation. Analysis: import.analyse_external_idents. Example: Norwegian organisation number, digits exactly 9 plus mod 11 (weights 3 2 7 6 5 4 3 2): 123456785 passes, 123456789 fails 'tax_ident: last digit is not a valid check digit'. Custom: ^[A-Z]{2}[0-9]{6}$ shown as written. Exemption example: rule set to 9 digits with 5-digit numbers stored; admin sees them, confirms, they are exempted; a new 5-digit number is refused; an exempted unit imports again unchanged. Hierarchical types: the rule applies to the full value; open whether per label.

## Depends on

## Acceptance
- [ ] SQL test: an import with values passing, failing the expression and failing the check function gives errors with the type's messages in the identifier's column; red on master
- [ ] SQL test: setting a rule lists the stored failing values without applying; confirming records their exemptions; a new failing value is refused and an exempted one imports unchanged
- [ ] An installation-written function in the check schema with the fixed signature is listed on the admin page and run by import analysis, and survives an upgrade
- [ ] The admin page writes and recognises the simple forms, shows custom expressions in the tester, and the tester's results match import analysis for the same samples; checked in Chromium and Firefox

## Notes


Delegated 2026-12-02 20:21 to stallion in statbus_b.
stallion 20:21: design sent to hibiscus (tables/columns, external_ident_value_error, ident_check schema + discovery, exemptions keyed by type+value, preview/apply confirm RPCs, trigger + analyse_external_idents, regulex MIT). Waiting for go before building.
Stallion's design 20:21 (summary): external_ident_type gains value_expression, check_function, rule_message, rule_since; one function public.external_ident_value_error(type_id, value) used by import analysis, the edit guard and the admin tester; schema ident_check with shipped mod11 and luhn, installation functions discovered from pg_proc there, kept by upgrade and reset; exemptions in public.external_ident_exemption keyed by (type, value), unique per type like the identifier itself; preview RPC then apply RPC with the confirmed count; BEFORE trigger on external_ident as last guard; regulex (MIT) or regexp-tree (MIT) only explains, the database decides. Hibiscus review points: store the check function by name (text, validated) rather than regprocedure, since dropping an installation function leaves a dangling oid; measure the row guard on a large import (dynamic EXECUTE per row). Presented to owner.
## History
- 2026-12-02T20:20 todo -> doing/active (take with pprqev)
