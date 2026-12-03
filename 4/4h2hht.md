---
id: 4h2hht
title: "Identifier types validate values by a check function (delivery 2)"
state: "done"
type: feature
priority: ""
assignee: ["hibiscus"]
labels: []
group: ""
rank: "zzzzzzzzzzzl"
created: 2026-12-02
updated: 2026-12-02
model: "claude-opus-5-5"
branch: "master"
worktree: "/Users/jhf/ssb/statbus_test"
done_at: "2026-12-02T23:04"
---

## Goal
A regular identifier value also passes its type's chosen check function, such as mod 11 or Luhn, or an installation's own.

## Purpose
Owner 2026-12-02: check digits catch mistyped numbers a regular expression cannot. Delivery 2 of identifier validation, after mfsh20.

## Principle
Delivery 2 of identifier validation (owner 2026-12-02). 1. A check function is (value text) RETURNS public.ident_check_result (a domain over text), in any schema: PostgreSQL's own pattern for pluggable functions (RETURNS trigger, fdw_handler). It returns null when the value is valid and what is wrong with this value when not. Its COMMENT ON FUNCTION says what the check is. It is one SQL expression, LANGUAGE sql IMMUTABLE PARALLEL SAFE, so the planner inlines it. 2. Discovery: the admin page lists pg_proc rows returning ident_check_result with one text argument, with their comments. Registration: the admin chooses one per type (or none); the type stores its name; nothing runs unless chosen. StatBus ships luhn, mod11_weights_2_7 and mod97_divisible, named by the algorithm and its parameters (Lego principle: the type's regular expression gives length and format, the function only the check digits; a country name appears only in the COMMENT, which says what the function covers and where it is used); installations write their own the same way, the guide shows how and why one expression is fast; upgrade and reset keep installation functions. 3. Import analysis runs one set-based UPDATE per type over all rows with the chosen function inlined (built once with format, never EXECUTE per row); expression first, then the function; the failing value is shown with the returned reason and the function's comment. mfsh20's exemptions apply alike. 4. REST: computed field public.value_error(external_ident) shows why a stored value fails (for pages of rows, not bulk); RPC ident_check_test(type, values[]) tests sample values before a rule is saved; rule preview and apply stay set-based. Check functions themselves are not exposed through PostgREST. Out of scope: rules spanning two identifiers (e.g. B = A plus A's check digits).

## Details
Norwegian organisation number: regular expression ^[0-9]{9}$ plus mod11_weights_2_7 (weights 2..7 repeating from the right, = 3 2 7 6 5 4 3 2 on the first 8 digits; check = 11 - sum mod 11, 11 -> 0, 10 -> no valid number): 123456785 passes, 123456789 fails 'tax_ident: last digit is not a valid check digit'. Moroccan ICE: ^[0-9]{15}$ plus mod97_divisible (whole number a multiple of 97, last two digits not 00): 003976749000084 and 001534931000016 pass, 003976749000085 fails. Store the function by name, not regprocedure (a dropped installation function must give a clear error, not a dangling oid). Release: goes into v2026.12.2-rc.02.

## Depends on
- mfsh20
## Acceptance
- [x] SQL test: an import with values failing the chosen check function gives errors with the function's reason in the identifier's column; red before
- [x] An installation-written function in ident_check with the fixed signature is listed on the admin page, can be chosen, is run by import analysis, and survives an upgrade and a reset
- [x] StatBus ships mod11, Luhn and mod97 (last two digits are the check digits of the rest); each has a SQL test with a passing and a failing value
- [x] Norway: with the shipped Norwegian organisation number check chosen for tax_ident, every legal unit and establishment number in samples/norway passes, and a mistyped one fails with the reason and the function's comment
- [x] The computed field value_error(external_ident) and the RPC ident_check_test give the same answer as import analysis for the same values

## Notes

Owner 2026-12-02: one installation has an identifier B formed from another identifier A plus A's remainder of division by 97, concatenated (B = A || A mod 97). Two separate checks: (1) B's own check digits: the last two digits equal the rest mod 97, a single-value check function (ship mod97 alongside mod11 and Luhn; confirm the exact variant: remainder as is, or 98 minus remainder as in ISO 7064 MOD 97-10/IBAN, and zero padding to 2 digits); (2) B's prefix equals the same unit's A: a cross-identifier rule, not covered by the (value text) signature. Open with owner: whether (2) belongs here.

Owner 2026-12-02: only (1), B's own check digits by mod 97. The cross-identifier rule (B's prefix equals A) is out of scope. Ship a mod97 check function; confirm the variant (plain remainder vs 98 minus remainder) against real values before building.

Prototype (hibiscus 20:59, tmp/mfsh20-mod11-probe*.sql, rolled back, slot statbus_test with 1,958,246 BRREG tax_idents): Norwegian organisation number = 9 digits, weights 3 2 7 6 5 4 3 2 on the first 8, check = 11 - (sum mod 11), 11 -> 0, 10 -> no valid number. All real BRREG numbers pass; the 4 failures are test-made (457100003, 457100006, 857100003, 857100006). Timing over 1.96M: regex ^[0-9]{9}$ 0.36 s; mod 11 as one SQL expression (LANGUAGE sql IMMUTABLE, inlined) 0.94 s; mod 11 written with unnest+sum 4.7 s. Design consequence: shipped functions are single-expression LANGUAGE sql IMMUTABLE PARALLEL SAFE so the planner inlines them; analysis calls the chosen function inside one set-based UPDATE built with format('%I.%I', ...) once per type, never EXECUTE per row; the guide tells installations to write one SQL expression and shows the timing difference. Norway is the acceptance case: every sample BRREG legal unit and establishment number passes.

Owner 21:04 discussion + prototype (tmp/mfsh20-domain-probe.sql, rolled back): follow PostgreSQL's own pattern for pluggable functions (a trigger RETURNS trigger, an FDW handler RETURNS fdw_handler, a table access method RETURNS table_am_handler; CREATE TRIGGER/FDW/ACCESS METHOD then registers it and checks the type). Here: a domain public.ident_check_result over text marks a check function: (value text) RETURNS ident_check_result, in any schema, no naming convention needed; the admin page lists pg_proc where prorettype = that domain and the single arg is text; choosing one per type is the registration. COMMENT ON FUNCTION explains what the check is about: shown on the admin page and with the failing value on the import job (the returned text says what is wrong with this value, the comment says what the check is). Same speed as text return (0.91 s over 1.96M, still inlined). The UI never calls check functions directly: public RPCs (list functions with comments, test sample values for a type) wrap them, so the functions need not be exposed through PostgREST.

Delegated 2026-12-02 21:27 to stallion in statbus_b. mod97 variant waits for the owner's real pairs; mod 11 and Luhn first.


Moroccan ICE (Identifiant Commun de l'Entreprise), found 2026-12-02 by hibiscus: 15 digits = 9 enterprise + 4 establishment (0000 head office) + 2 check digits; key = 97 - ((first 13 digits x 100) mod 97), 97 when that remainder is 0; equivalently the whole 15-digit number is divisible by 97 and the key is 01..97. Verified on two published real ICEs: 003976749000084 and 001534931000016 (both mod 97 = 0; the plain-remainder and IBAN 98-minus variants do not match). Sources are secondary (Moroccan accounting/registry sites); one notes no official text was found, so confirm with the installation's own values. Ship as ma_ice: value ~ '^[0-9]{15}$' AND value::bigint % 97 = 0 AND right(value, 2) <> '00'.
Terminology (owner): the ICE's 9 'entreprise' digits identify what StatBus calls the legal unit; the next 4 the establishment. COMMENT and messages say legal unit/establishment.
Owner 21:40: check functions are named after the algorithm: mod11, luhn, mod97. The type's regular expression carries length/format (e.g. ^[0-9]{15}$ for ICE), the function only the check digits. The COMMENT says the variant and where it is used (mod11 weights 3 2 7 6 5 4 3 2, Norwegian organisation number; mod97 whole number divisible by 97, Moroccan ICE). Supersedes the ma_ice name in the earlier note.
Owner 21:42 naming principle (Lego): the regular expression gives length/format; the check function is the algorithm, named by its standard name, or by its parameters when it has variants; country names only when the algorithm is truly country-specific. Shipped: luhn; mod11_weights_2_7 (weights 2..7 repeating from the right, = 3 2 7 6 5 4 3 2 on 8 digits; 10 -> invalid; Norwegian organisation number); mod97_divisible (whole number a multiple of 97; Moroccan ICE). COMMENT says what it covers and where it is used.


stallion: landed c64fb01fa. Migration 20261202212929, test 460 (+459 updated). Shipped ident_check.luhn, mod11_weights_2_7, mod97_divisible (owner naming); ICE 003976749000084/001534931000016 pass, 003976749000085 fails. Red before: test 460 calls ident_check_test/ident_check_function/ident_check.* which do not exist on master. 460.4: all 73,824 organisation numbers (40,983 distinct, >30 files) in samples/norway pass ^[0-9]{9}$ + mod11_weights_2_7; mistyped 123456789/460000002 fail with reason and comment. 460.5-8: installation function ident_check.even_digit_sum listed with comment, chosen, run by import (error in stat_ident_raw with reason + comment); 460.12 survives reset customisation (types' rules cleared, function still listed). 460.9: value_error and ident_check_test equal import messages. 460.11: dropped function errors naming it. Upgrade: migrations only create/replace shipped names, never drop ident_check. Perf 50k LU import: no function 48.5/43.4 s, mod11 43.9/49.4 s (no measurable difference). e2e (check function picker + tester) Chromium+Firefox pass. Functions kept in ident_check (not public) per 'not exposed through PostgREST'.
landed c64fb01 on master 2026-12-02: db, app: identifier types validate values by a check function (4h2hht)
hibiscus review of c64fb01fa: accepted. Functions in schema ident_check (not exposed by PostgREST, per principle 4). mod11_weights_2_7 and luhn use generate_series+sum (variable length); timing over ~1M asked of stallion. Lands in rc.02.
stallion: perf follow-up. 1M generated 9-digit numbers, regex ^[0-9]{9}$ only 0.5-1.1 s; regex + mod11_weights_2_7 as landed in c64fb01fa (generate_series+sum sublink, not inlined) 53-84 s: far over 10 s/M. Fixed in bf662a388 (migration 20261202220054): mod11 and luhn spelled out per digit position (up to 18/19 digits), one inlinable expression: 5.1 s per million (mod97_divisible already one expression). Tests 459/460 green after; Fast Tests on c64fb01fa was cancelled (superseded by later pushes); Harness Selftest on c64 failed in its sb build fallback (manifest unknown), passing on later SHAs.
check 1: see notes: test 460 (sections .4-.12) and e2e identifier-type-value-rule.spec.ts; c64fb01fa + bf662a388
check 2: see notes: test 460 (sections .4-.12) and e2e identifier-type-value-rule.spec.ts; c64fb01fa + bf662a388
check 3: see notes: test 460 (sections .4-.12) and e2e identifier-type-value-rule.spec.ts; c64fb01fa + bf662a388
check 4: see notes: test 460 (sections .4-.12) and e2e identifier-type-value-rule.spec.ts; c64fb01fa + bf662a388
check 5: see notes: test 460 (sections .4-.12) and e2e identifier-type-value-rule.spec.ts; c64fb01fa + bf662a388
landed bf662a3 on master 2026-12-02: db: check functions mod11_weights_2_7 and luhn as one inlined expression…
hibiscus review of bf662a388: accepted. mod11_weights_2_7 (2-18 digits) and luhn (2-19) spelled out per position so the planner inlines them: 5.1 s per million vs 53-84 s with the scalar subquery; regex alone 0.5 s. Positions beyond the value read '' -> 0 (substr with start <= 0). Waiting: Fast Tests on a SHA containing it.
stallion: Fast Tests success on exercised-sha=bf662a388 (and on a187675 which contains c64fb01fa).
## History
- 2026-12-02T21:27 todo -> doing/active (take with ck1crs)
- 2026-12-02T23:04 doing/active -> done (done); was doing_since: 2026-12-02T21:27; doing_with: ck1crs
