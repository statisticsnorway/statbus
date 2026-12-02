BEGIN;

\i test/setup.sql

-- mfsh20: an identifier type's rule (external_ident_type.value_expression, a PostgreSQL regular
-- expression) decides which values import and edits accept, through
-- public.external_ident_value_error. A stored value that fails a newly set rule stays only with
-- an exemption (public.external_ident_exemption), recorded when the admin confirms the values
-- public.external_ident_type_rule_preview showed them (public.external_ident_type_rule_apply).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

\echo "459.1 the tester gives, per sample, what the database decides under a proposed rule"
SELECT sample, error FROM public.ident_check_test('tax_ident', '^[0-9]{9}$', NULL, NULL,
    ARRAY['123456785', '12345', '12345678X', '1234567890']);
SELECT sample, error FROM public.ident_check_test('stat_ident', '^[A-Z]{2}[0-9]{6}$',
    'stat_ident: two capital letters, then six digits', NULL, ARRAY['AB123456', 'ab123456', 'AB12345']);

\echo "459.2 an expression that does not compile is refused with PostgreSQL's reason"
SAVEPOINT invalid_expression;
SELECT * FROM public.ident_check_test('tax_ident', '^[0-9{9}$', NULL, NULL, ARRAY['1']);
ROLLBACK TO SAVEPOINT invalid_expression;

-- Units registered before any rule: two with 5-digit numbers, one with 9 digits.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_mfsh20_before', 'Test 459 before the rule', 'Test 459 (mfsh20)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_mfsh20_before_upload (valid_from, valid_to, tax_ident, stat_ident, name)
VALUES ('2025-01-01', 'infinity', '45901', 'AB000001', 'Old number one'),
       ('2025-01-01', 'infinity', '45902', 'AB000002', 'Old number two'),
       ('2025-01-01', 'infinity', '459000003', 'AB000003', 'Nine digits');
CALL worker.process_tasks(p_queue => 'import');

\echo "459.3 the units are registered"
SELECT slug, state, total_rows, imported_rows FROM public.import_job WHERE slug = 'import_mfsh20_before';

\echo "459.4 the preview lists the stored values that fail 9 digits and changes nothing"
SELECT ident, unit_type, error FROM public.external_ident_type_rule_preview('tax_ident', '^[0-9]{9}$');
SELECT code, value_expression, rule_since IS NOT NULL AS has_rule_since FROM public.external_ident_type WHERE code = 'tax_ident';
SELECT count(*) AS exemptions FROM public.external_ident_exemption;

\echo "459.5 setting the rule directly while stored values fail it is refused"
SAVEPOINT direct_update;
UPDATE public.external_ident_type SET value_expression = '^[0-9]{9}$' WHERE code = 'tax_ident';
ROLLBACK TO SAVEPOINT direct_update;

\echo "459.6 confirming a different count than the preview showed is refused"
SAVEPOINT wrong_count;
SELECT public.external_ident_type_rule_apply('tax_ident', '^[0-9]{9}$', NULL, NULL, 1);
ROLLBACK TO SAVEPOINT wrong_count;

\echo "459.7 confirming the shown values records their exemptions, then the rule takes effect"
SELECT public.external_ident_type_rule_apply('tax_ident', '^[0-9]{9}$', NULL, NULL, 2) AS exempted;
SELECT public.external_ident_type_rule_apply('stat_ident', '^[A-Z]{2}[0-9]{6}$',
    'stat_ident: two capital letters, then six digits', NULL, 0) AS exempted;
SELECT code, value_expression, rule_message, rule_since IS NOT NULL AS has_rule_since
FROM public.external_ident_type WHERE code IN ('tax_ident', 'stat_ident') ORDER BY code;
SELECT t.code, ex.ident, ex.reason = 'present before the rule of ' || to_char(current_date, 'YYYY-MM-DD') AS reason_names_today,
       u.email AS recorded_by
FROM public.external_ident_exemption AS ex
JOIN public.external_ident_type AS t ON t.id = ex.type_id
JOIN auth.user AS u ON u.id = ex.edit_by_user_id
ORDER BY ex.ident;
SELECT count(*) AS still_failing_unexempted FROM public.external_ident_type_rule_preview('tax_ident', '^[0-9]{9}$');

\echo "459.8 an import: passing values, an exempted value unchanged, and values failing each type's rule"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_mfsh20_after', 'Test 459 after the rule', 'Test 459 (mfsh20)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_mfsh20_after_upload (valid_from, valid_to, tax_ident, stat_ident, name)
VALUES ('2026-01-01', 'infinity', '45901', 'AB000001', 'Old number one, renamed'),
       ('2026-01-01', 'infinity', '459000004', 'AB000004', 'New and valid'),
       ('2026-01-01', 'infinity', '45905', 'AB000005', 'New with 5 digits'),
       ('2026-01-01', 'infinity', '459000006', 'ab000006', 'New with a lower-case stat_ident'),
       ('2026-01-01', 'infinity', '4590000X7', 'AB000007', 'New with a letter in tax_ident');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, total_rows, imported_rows FROM public.import_job WHERE slug = 'import_mfsh20_after';
SELECT dt.row_id, dt.name_raw, dt.state, dt.action, e.key, e.value
FROM public.import_mfsh20_after_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "459.9 the exempted unit kept its number and took the new name; the valid unit is new"
SELECT ei.ident, lu.name, lu.valid_from
FROM public.external_ident AS ei
JOIN public.external_ident_type AS t ON t.id = ei.type_id AND t.code = 'tax_ident'
JOIN public.legal_unit AS lu ON lu.id = ei.legal_unit_id
ORDER BY ei.ident, lu.valid_from;

\echo "459.10 a person's edit of an identifier is held to the rule; an exempted value is kept"
SAVEPOINT edit_refused;
UPDATE public.external_ident SET ident = '45999'
 WHERE ident = '459000003' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident');
ROLLBACK TO SAVEPOINT edit_refused;
UPDATE public.external_ident SET edit_comment = 'Kept as it was'
 WHERE ident = '45902' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident');
UPDATE public.external_ident SET ident = '459000033'
 WHERE ident = '459000003' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident');
SELECT ident, edit_comment FROM public.external_ident
WHERE type_id = (SELECT id FROM public.external_ident_type WHERE code = 'tax_ident') AND ident IN ('45902', '459000033')
ORDER BY ident;

\echo "459.11 removing the rule accepts any value again"
SELECT public.external_ident_type_rule_apply('tax_ident', '', NULL, NULL, 0) AS exempted;
SELECT code, value_expression, rule_since FROM public.external_ident_type WHERE code = 'tax_ident';

ROLLBACK;
