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
    confirmed_count => 1);
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT failing_save;
SELECT * FROM stat_ident_rule;

\echo "478.2 Save sets the rule, exempts the value shown and writes the other fields at once"
SELECT public.external_ident_type_save(
    type_id => (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident'),
    name => 'Statistical number', code => 'stat_ident', description => NULL, shape => 'regular',
    labels => NULL, priority => 2, enabled => true,
    rule_changed => true, value_expression => '^[A-Z]{2}[0-9]{6}$', rule_message => NULL, check_function => NULL,
    confirmed_count => 1) AS exempted;
SELECT * FROM stat_ident_rule;

\echo "478.3 the exemption tells why it cannot be removed while a unit stores the value, naming the unit"
SELECT ex.ident, public.removal_refusal(ex) AS removal_refusal
  FROM public.external_ident_exemption AS ex WHERE ex.ident = '45901';

\echo "478.4 removing it is refused while the unit stores the value: the exemption stays"
SAVEPOINT held;
\set ON_ERROR_STOP off
DELETE FROM public.external_ident_exemption WHERE ident = '45901';
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT held;
SELECT * FROM stat_ident_rule;

\echo "478.5 once the unit's value is corrected, nothing refuses, and the exemption is removed"
UPDATE public.external_ident SET ident = 'NO100002'
 WHERE ident = '45901' AND type_id = (SELECT id FROM public.external_ident_type WHERE code = 'stat_ident');
SELECT ex.ident, public.removal_refusal(ex) AS removal_refusal
  FROM public.external_ident_exemption AS ex WHERE ex.ident = '45901';
DELETE FROM public.external_ident_exemption WHERE ident = '45901';
SELECT * FROM stat_ident_rule;

\echo "478.6 a refused value gives a short message; the explanation is separate"
SELECT sample, error, detail FROM public.ident_check_test('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7',
    ARRAY['123456785', '123456789', '12345678']);

\echo "478.7 the preview lists the rows of the first values only, with the count of all distinct failing values"
SELECT ident, unit_type, failing_count
  FROM public.external_ident_type_rule_preview_listed('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7', listed => 1);
SELECT count(DISTINCT ident) AS all_failing
  FROM public.external_ident_type_rule_preview('tax_ident', '^[0-9]{9}$', NULL, 'ident_check.mod11_weights_2_7');

\echo "478.8 Add exemption takes a value not yet stored that fails the rule, with its reason"
INSERT INTO public.external_ident_exemption (type_id, ident, reason)
SELECT id, '45950', 'Old register number, to be imported' FROM public.external_ident_type WHERE code = 'stat_ident';
SELECT * FROM stat_ident_rule;

\echo "478.9 a value that passes the rule needs no exemption, and is refused in short words"
SAVEPOINT passes;
\set ON_ERROR_STOP off
INSERT INTO public.external_ident_exemption (type_id, ident, reason)
SELECT id, 'NO100003', 'Not needed' FROM public.external_ident_type WHERE code = 'stat_ident';
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT passes;

\echo "478.10 a value that passes the pattern but fails the check function is exempted"
SELECT public.external_ident_type_save(
    type_id => id, name => name, code => code, description => description, shape => shape,
    labels => NULL, priority => priority, enabled => enabled,
    rule_changed => true, value_expression => '^[0-9]{9}$', rule_message => NULL,
    check_function => 'ident_check.mod11_weights_2_7', confirmed_count => 2) AS exempted
  FROM public.external_ident_type WHERE code = 'tax_ident';
INSERT INTO public.external_ident_exemption (type_id, ident, reason)
SELECT id, '123456789', 'Mistyped at the source' FROM public.external_ident_type WHERE code = 'tax_ident';
-- The saved rule's reason names the day it was saved; <today> stands for it so the
-- expected output holds on any day.
SELECT ex.ident, replace(ex.reason, to_char(current_date, 'YYYY-MM-DD'), '<today>') AS reason
  FROM public.external_ident_exemption AS ex
  JOIN public.external_ident_type AS t ON t.id = ex.type_id WHERE t.code = 'tax_ident' ORDER BY ex.ident;

\echo "478.11 a value already exempt is refused in short words"
SAVEPOINT twice;
\set ON_ERROR_STOP off
INSERT INTO public.external_ident_exemption (type_id, ident, reason)
SELECT id, '45950', 'Again' FROM public.external_ident_type WHERE code = 'stat_ident';
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT twice;

\echo "478.12 a reason is required"
SAVEPOINT no_reason;
\set ON_ERROR_STOP off
INSERT INTO public.external_ident_exemption (type_id, ident, reason)
SELECT id, '45951', ' ' FROM public.external_ident_type WHERE code = 'stat_ident';
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT no_reason;

ROLLBACK;
