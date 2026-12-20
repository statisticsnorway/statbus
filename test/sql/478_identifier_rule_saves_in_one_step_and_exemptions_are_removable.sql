BEGIN;

\i test/setup.sql

-- 07z9tt: Save is the one commit point of the identifier type dialog
-- (public.external_ident_type_save): the rule, the exemptions of the stored values that fail it,
-- and the type's other fields are written in one transaction. An exemption is removable once no
-- unit stores a value that would then fail its rule (admin.external_ident_exemption_remove_guard):
-- every stored identifier passes its rule or is exempt.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_478_units', 'Test 478', 'Test 478 (07z9tt)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_478_units_upload (valid_from, valid_to, tax_ident, stat_ident, name)
VALUES ('2025-01-01', 'infinity', '478000001', '45901', 'Old register number'),
       ('2025-01-01', 'infinity', '478000002', 'NO100001', 'New register number');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM public.import_job WHERE slug = 'import_478_units';

CREATE TEMP VIEW stat_ident_rule AS
SELECT t.name, t.value_expression, t.rule_message,
       (SELECT array_agg(ex.ident ORDER BY ex.ident) FROM public.external_ident_exemption AS ex WHERE ex.type_id = t.id) AS exempted
  FROM public.external_ident_type AS t WHERE t.code = 'stat_ident';

SET client_min_messages = warning;

\echo "478.1 a Save whose other fields fail (a code already taken) writes neither the rule nor its exemptions"
SAVEPOINT failing_save;
\set ON_ERROR_STOP off
SELECT public.external_ident_type_save(
    type_id => (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident'),
    name => 'Statistical Identifier', code => 'tax_ident', description => NULL, shape => 'regular',
    labels => NULL, priority => 2, enabled => true,
    rule_changed => true, value_expression => '^[A-Z]{2}[0-9]{6}$', rule_message => NULL, check_function => NULL,
    confirmed_count => 1, remove_exemption_ids => NULL);
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT failing_save;
SELECT * FROM stat_ident_rule;

\echo "478.2 Save sets the rule, exempts the value shown and writes the other fields at once"
SELECT public.external_ident_type_save(
    type_id => (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident'),
    name => 'Statistical number', code => 'stat_ident', description => NULL, shape => 'regular',
    labels => NULL, priority => 2, enabled => true,
    rule_changed => true, value_expression => '^[A-Z]{2}[0-9]{6}$', rule_message => NULL, check_function => NULL,
    confirmed_count => 1, remove_exemption_ids => NULL) AS exempted;
SELECT * FROM stat_ident_rule;

\echo "478.3 the exemption tells why it cannot be removed while a unit stores the value, naming the unit"
SELECT ex.ident, public.removal_refusal(ex) AS removal_refusal
  FROM public.external_ident_exemption AS ex WHERE ex.ident = '45901';

\echo "478.4 a Save that removes it is refused as a whole: the renamed type and the exemption stay as they were"
SAVEPOINT held;
\set ON_ERROR_STOP off
SELECT public.external_ident_type_save(
    type_id => (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident'),
    name => 'Statistical register number', code => 'stat_ident', description => NULL, shape => 'regular',
    labels => NULL, priority => 2, enabled => true,
    rule_changed => false, value_expression => NULL, rule_message => NULL, check_function => NULL,
    confirmed_count => 0,
    remove_exemption_ids => ARRAY(SELECT id FROM public.external_ident_exemption WHERE ident = '45901'));
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT held;
SELECT * FROM stat_ident_rule;

\echo "478.5 once the unit's value is corrected, nothing refuses, and Save removes the exemption with the other fields"
UPDATE public.external_ident SET ident = 'NO100002'
 WHERE ident = '45901' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident');
SELECT ex.ident, public.removal_refusal(ex) AS removal_refusal
  FROM public.external_ident_exemption AS ex WHERE ex.ident = '45901';
SELECT public.external_ident_type_save(
    type_id => (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident'),
    name => 'Statistical register number', code => 'stat_ident', description => NULL, shape => 'regular',
    labels => NULL, priority => 2, enabled => true,
    rule_changed => false, value_expression => NULL, rule_message => NULL, check_function => NULL,
    confirmed_count => 0,
    remove_exemption_ids => ARRAY(SELECT id FROM public.external_ident_exemption WHERE ident = '45901')) AS exempted;
SELECT * FROM stat_ident_rule;

\echo "478.6 a refused value gives a short message; the explanation is separate"
SELECT sample, error, detail FROM public.ident_check_test('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7',
    ARRAY['123456785', '123456789', '12345678']);

\echo "478.7 the preview lists the rows of the first values only, with the count of all distinct failing values"
SELECT ident, unit_type, failing_count
  FROM public.external_ident_type_rule_preview_listed('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7', listed => 1);
SELECT count(DISTINCT ident) AS all_failing
  FROM public.external_ident_type_rule_preview('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7');

ROLLBACK;
