BEGIN;

\i test/setup.sql

-- 2tsdqp: a sector belongs to the unit the establishment answers to. An establishment of a legal
-- unit (establishment_formal) takes its sector from its legal unit: the table allows sector_id only
-- with enterprise_id ('enterprise_id enables sector_id'). Analysis refuses a sector code on such a
-- row, saying the sector belongs to its legal unit (dev job 5, 2026-11-17: 48 rows passed analysis
-- and processing failed the job). An establishment directly under an enterprise
-- (establishment_informal) needs and keeps its own sector.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

SELECT code AS sector_code FROM public.sector_enabled WHERE code IS NOT NULL ORDER BY path LIMIT 1 \gset

-- A legal unit to hang the formal establishments on.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_sector_lu', 'Test 430 legal unit', 'Test 430 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_2tsdqp_sector_lu_upload (valid_from, valid_to, tax_ident, name) VALUES
    ('2024-01-01', 'infinity', '426000001', 'Legal unit of test 426');
CALL worker.process_tasks(p_queue => 'import');

-- Establishments of that legal unit: one with a sector code, one without.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_sector_formal', 'Test 430 formal establishments', 'Test 430 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_2tsdqp_sector_formal_upload (valid_from, valid_to, tax_ident, legal_unit_tax_ident, name, sector_code) VALUES
    ('2024-01-01', 'infinity', '426000101', '426000001', 'Formal with a sector', :'sector_code'),
    ('2024-01-01', 'infinity', '426000102', '426000001', 'Formal without a sector', NULL);
CALL worker.process_tasks(p_queue => 'import');

\echo "430.1 the formal job finishes without a processing error"
SELECT slug, state, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug = 'import_2tsdqp_sector_formal';

\echo "430.2 the formal row with a sector is refused, saying the sector belongs to its legal unit; the other is used"
SELECT dt.row_id, dt.name_raw, dt.state, dt.action, e.key, e.value
FROM public.import_2tsdqp_sector_formal_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

-- An establishment directly under an enterprise, with its own sector.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_sector_informal', 'Test 430 informal establishment', 'Test 430 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_without_lu_source_dates';
INSERT INTO public.import_2tsdqp_sector_informal_upload (valid_from, valid_to, tax_ident, name, sector_code) VALUES
    ('2024-01-01', 'infinity', '426000201', 'Informal with a sector', :'sector_code');
CALL worker.process_tasks(p_queue => 'import');

\echo "430.3 the informal establishment is stored with its own sector"
SELECT j.state, es.name, s.code = :'sector_code' AS has_the_sector
FROM public.import_job AS j
CROSS JOIN public.establishment AS es
LEFT JOIN public.sector AS s ON s.id = es.sector_id
WHERE j.slug = 'import_2tsdqp_sector_informal' AND es.name = 'Informal with a sector';

ROLLBACK;
