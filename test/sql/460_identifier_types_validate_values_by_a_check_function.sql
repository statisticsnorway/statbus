BEGIN;

\i test/setup.sql

-- 4h2hht: an identifier type may choose a check function: (value text) RETURNS
-- public.ident_check_result, in any schema, its COMMENT ON FUNCTION saying what it checks.
-- StatBus ships check functions named after their algorithm in schema ident_check (mod 11 with
-- weights 2 to 7, Luhn, mod 97 divisible); the type's regular expression chooses the length and
-- format. An installation adds its own the same way. Import analysis, the guards, the computed field
-- public.value_error and the tester public.ident_check_test all use the one rule definition
-- admin.external_ident_rule_sql, so they give the same message for the same value.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

\echo "460.1 the shipped check functions are listed with what they check"
SELECT name, description FROM public.ident_check_function ORDER BY name;

\echo "460.2 Norwegian organisation number, ^[0-9]{9}$ with mod 11: a valid number passes, a mistyped one fails"
SELECT sample, error FROM public.ident_check_test('tax_ident', '^[0-9]{9}$', 'tax_ident: must be 9 digits', 'ident_check.mod11_weights_2_7',
    ARRAY['123456785', '123456789', '460000009', '460000002', '12345678']);

\echo "460.3 Luhn: a valid number passes, a mistyped one fails"
SELECT sample, error FROM public.ident_check_test('stat_ident', NULL, NULL, 'ident_check.luhn',
    ARRAY['79927398713', '79927398710', '4539578763621486', '4539578763621487']);

\echo "460.3b Moroccan ICE, ^[0-9]{15}$ with mod 97 divisible: published numbers pass, a mistyped one fails"
SELECT sample, error FROM public.ident_check_test('stat_ident', '^[0-9]{15}$', NULL, 'ident_check.mod97_divisible',
    ARRAY['003976749000084', '001534931000016', '003976749000085', '00397674900008', '000000000000000']);

\echo "460.4 Norway: every organisation number in samples/norway passes ^[0-9]{9}$ with mod 11"
CREATE TEMP TABLE norway_number (file text, number text);
\copy norway_number FROM PROGRAM 'awk -F, ''FNR==1{ok=($1=="organisasjonsnummer"||$1=="tax_ident");next} ok{gsub(/"/,"",$1); print FILENAME "," $1}'' samples/norway/*/*.csv' WITH (FORMAT csv)
SELECT count(*) > 70000 AS many_numbers, count(DISTINCT file) > 30 AS many_files FROM norway_number;
SELECT count(*) AS failing
FROM public.ident_check_test('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7',
    (SELECT array_agg(DISTINCT number) FROM norway_number))
WHERE error IS NOT NULL;

\echo "460.5 an installation writes its own check function; it is listed with its comment"
-- An installation writes it as the database owner, e.g. through ./sb psql.
RESET ROLE;
CREATE FUNCTION ident_check.even_digit_sum(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $$
    SELECT CASE
        WHEN value !~ '^[0-9]+$' THEN 'must be digits only'
        WHEN (SELECT sum(substr(value, position, 1)::int) FROM generate_series(1, length(value)) AS position) % 2 <> 0
            THEN 'the digit sum is odd'
    END
$$;
COMMENT ON FUNCTION ident_check.even_digit_sum(text) IS 'Test 460 installation check: digits whose sum is even.';
CREATE FUNCTION ident_check.not_a_check(value text) RETURNS text LANGUAGE sql IMMUTABLE AS $$ SELECT NULL::text $$;
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT name, description FROM public.ident_check_function ORDER BY name;

\echo "460.6 a function that does not return ident_check_result cannot be chosen"
SAVEPOINT not_a_check;
UPDATE public.external_ident_type SET check_function = 'ident_check.not_a_check' WHERE code = 'stat_ident';
ROLLBACK TO SAVEPOINT not_a_check;
SAVEPOINT missing;
UPDATE public.external_ident_type SET check_function = 'ident_check.no_such_check' WHERE code = 'stat_ident';
ROLLBACK TO SAVEPOINT missing;

-- Units registered before any check: one with a mistyped organisation number, one with an odd stat_ident.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_4h2hht_before', 'Test 460 before the check', 'Test 460 (4h2hht)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_4h2hht_before_upload (valid_from, valid_to, tax_ident, stat_ident, name)
VALUES ('2025-01-01', 'infinity', '460000009', '2000', 'Valid number'),
       ('2025-01-01', 'infinity', '460000001', '2002', 'Old mistyped number'),
       ('2025-01-01', 'infinity', '460000017', '3000', 'Old odd stat_ident');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, total_rows, imported_rows FROM public.import_job WHERE slug = 'import_4h2hht_before';

\echo "460.7 choosing a check function previews the stored values it fails, then exempts them"
SELECT ident, unit_type, error FROM public.external_ident_type_rule_preview('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7');
SELECT public.external_ident_type_rule_apply('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7', 1) AS exempted;
SELECT public.external_ident_type_rule_apply('stat_ident', '^[0-9]+$', NULL, 'ident_check.even_digit_sum', 1) AS exempted;
SELECT code, value_expression, check_function, rule_since IS NOT NULL AS has_rule_since
FROM public.external_ident_type WHERE code IN ('tax_ident', 'stat_ident') ORDER BY code;
SELECT t.code, ex.ident FROM public.external_ident_exemption AS ex JOIN public.external_ident_type AS t ON t.id = ex.type_id ORDER BY t.code, ex.ident;

\echo "460.8 an import: each check function's failures are errors in the identifier's column, with the reason and the comment"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_4h2hht_after', 'Test 460 after the check', 'Test 460 (4h2hht)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_4h2hht_after_upload (valid_from, valid_to, tax_ident, stat_ident, name)
VALUES ('2026-01-01', 'infinity', '460000001', '2002', 'Old mistyped number, renamed'),
       ('2026-01-01', 'infinity', '460000025', '2004', 'New and valid'),
       ('2026-01-01', 'infinity', '460000002', '2006', 'New mistyped number'),
       ('2026-01-01', 'infinity', '460000033', '2007', 'New odd stat_ident'),
       ('2026-01-01', 'infinity', '46000004', '2008', 'New with 8 digits');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, total_rows, imported_rows FROM public.import_job WHERE slug = 'import_4h2hht_after';
SELECT dt.row_id, dt.name_raw, dt.state, dt.action, e.key, e.value
FROM public.import_4h2hht_after_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "460.9 the computed field value_error and the tester give import analysis's message for the same value"
WITH import_error AS (
    SELECT dt.tax_ident_raw AS value, dt.errors->>'tax_ident_raw' AS message
      FROM public.import_4h2hht_after_data AS dt WHERE dt.errors ? 'tax_ident_raw'
    UNION ALL
    SELECT dt.stat_ident_raw, dt.errors->>'stat_ident_raw'
      FROM public.import_4h2hht_after_data AS dt WHERE dt.errors ? 'stat_ident_raw'
)
SELECT ie.value,
       ie.message = tester.error AS tester_agrees
FROM import_error AS ie
CROSS JOIN LATERAL (
    SELECT t.error FROM public.external_ident_type AS eit
    CROSS JOIN LATERAL public.ident_check_test(eit.code, eit.value_expression, eit.rule_message, eit.check_function, ARRAY[ie.value]) AS t
    WHERE eit.code = CASE WHEN ie.value ~ '^[0-9]{8,9}$' THEN 'tax_ident' ELSE 'stat_ident' END
) AS tester
ORDER BY ie.value;
SELECT ei.ident, public.value_error(ei) AS value_error,
       public.value_error(ei) IS NOT DISTINCT FROM tester.error AS tester_agrees
FROM public.external_ident AS ei
JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code IN ('tax_ident', 'stat_ident')
CROSS JOIN LATERAL public.ident_check_test(eit.code, eit.value_expression, eit.rule_message, eit.check_function, ARRAY[ei.ident::text]) AS tester
WHERE ei.ident LIKE '4600%' OR ei.ident ~ '^[0-9]{4}$'
ORDER BY eit.code, ei.ident;

\echo "460.10 a person's edit to a value failing the check function is refused"
SAVEPOINT edit_refused;
UPDATE public.external_ident SET ident = '460000003'
 WHERE ident = '460000009' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident');
ROLLBACK TO SAVEPOINT edit_refused;

\echo "460.11 a chosen function that is dropped gives an error naming it"
SAVEPOINT dropped;
RESET ROLE;
DROP FUNCTION ident_check.even_digit_sum(text);
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT public.value_error(ei) FROM public.external_ident AS ei
 WHERE ei.ident = '2000' AND ei.type_id = (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident');
ROLLBACK TO SAVEPOINT dropped;

\echo "460.12 reset of the customisation removes the types' rules and keeps the installation's check function"
SELECT public.reset(true, 'customisation') IS NOT NULL AS reset_done \gset
SELECT code, value_expression, check_function, rule_since FROM public.external_ident_type
 WHERE code IN ('tax_ident', 'stat_ident') ORDER BY code;
SELECT name FROM public.ident_check_function ORDER BY name;
SELECT count(*) AS exemptions FROM public.external_ident_exemption;

ROLLBACK;
