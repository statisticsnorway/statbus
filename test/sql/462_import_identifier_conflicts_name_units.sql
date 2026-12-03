BEGIN;
\i test/setup.sql

\echo "Test 462: a row whose identifiers point at different units says, per identifier, its value and the"
\echo "unit (name, id) it resolves to (88xdxv). Legal units, establishments and the establishment's link"
\echo "to its legal unit."

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- ALFA AS and BETA AS, each with a tax_ident and a stat_ident, and one establishment each.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_462_lu', 'Test 462 legal units', 'Test 462', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_462_lu_upload(valid_from, valid_to, tax_ident, stat_ident, name) VALUES
    ('2023-01-01', 'infinity', '462000001', 'S-ALFA', 'ALFA AS'),
    ('2023-01-01', 'infinity', '462000002', 'S-BETA', 'BETA AS');
CALL worker.process_tasks(p_queue => 'import');

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_462_es', 'Test 462 establishments', 'Test 462', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_462_es_upload(valid_from, valid_to, tax_ident, stat_ident, name, legal_unit_tax_ident) VALUES
    ('2023-01-01', 'infinity', '462100001', 'S-ALFA-1', 'ALFA AVD 1', '462000001'),
    ('2023-01-01', 'infinity', '462100002', 'S-BETA-1', 'BETA AVD 1', '462000002');
CALL worker.process_tasks(p_queue => 'import');

\echo "The two legal units and two establishments exist:"
SELECT name FROM public.legal_unit WHERE name IN ('ALFA AS', 'BETA AS')
UNION ALL SELECT name FROM public.establishment WHERE name IN ('ALFA AVD 1', 'BETA AVD 1')
ORDER BY 1;

-- A message names a unit as "legal unit ALFA AS (id 12)". Ids vary between databases, so the test
-- shows a right id as "(id ✓)"; a wrong id stays a number in the output.
CREATE FUNCTION pg_temp.shown(t text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
    FOR r IN
        SELECT 'legal unit' AS kind, id, name FROM public.legal_unit WHERE name IN ('ALFA AS', 'BETA AS')
        UNION ALL
        SELECT 'establishment', id, name FROM public.establishment WHERE name IN ('ALFA AVD 1', 'BETA AVD 1')
    LOOP
        t := replace(t, format('%s %s (id %s)', r.kind, r.name, r.id), format('%s %s (id ✓)', r.kind, r.name));
    END LOOP;
    RETURN t;
END $$;

\echo "1 Legal units: tax_ident is ALFA AS's, stat_ident is BETA AS's."
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_462_lu_conflict', 'Test 462 legal unit conflict', 'Test 462', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_462_lu_conflict_upload(valid_from, valid_to, tax_ident, stat_ident, name) VALUES
    ('2023-01-01', 'infinity', '462000001', 'S-BETA', 'ALFA OR BETA');
CALL worker.process_tasks(p_queue => 'import');
SELECT key, pg_temp.shown(value) AS message
FROM public.import_462_lu_conflict_data, jsonb_each_text(errors) ORDER BY key;

\echo "2 Establishments: tax_ident is ALFA AVD 1's, stat_ident is BETA AVD 1's."
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_462_es_conflict', 'Test 462 establishment conflict', 'Test 462', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_462_es_conflict_upload(valid_from, valid_to, tax_ident, stat_ident, name, legal_unit_tax_ident) VALUES
    ('2023-01-01', 'infinity', '462100001', 'S-BETA-1', 'AVD 1 OR AVD 1', '462000001');
CALL worker.process_tasks(p_queue => 'import');
SELECT key, pg_temp.shown(value) AS message
FROM public.import_462_es_conflict_data, jsonb_each_text(errors) ORDER BY key;

\echo "3 Link to the legal unit: legal_unit_tax_ident is ALFA AS's, legal_unit_stat_ident is BETA AS's."
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_462_link_conflict', 'Test 462 link conflict', 'Test 462', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_462_link_conflict_upload(valid_from, valid_to, tax_ident, name, legal_unit_tax_ident, legal_unit_stat_ident) VALUES
    ('2023-01-01', 'infinity', '462100003', 'NEW AVD', '462000001', 'S-BETA');
CALL worker.process_tasks(p_queue => 'import');
SELECT key, pg_temp.shown(value) AS message
FROM public.import_462_link_conflict_data, jsonb_each_text(errors) ORDER BY key;

ROLLBACK;
