BEGIN;

\i test/setup.sql

-- 2tsdqp: a row that analysis passes is one processing can write. An update row for a unit that
-- exists, whose period starts before the unit's first stored version, makes the seeded merge mode
-- (insert_or_update = MERGE_ENTITY_PATCH) insert that earlier stretch from the file's columns alone.
-- Without a name (and, for an establishment of a legal unit, without its legal unit) processing
-- failed (Norway jobs 5 and 6, 2026-11-11). Analysis refuses such a row and names the unit's first
-- date; a nameless row inside the unit's life is a patch and is written as before.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A legal unit that exists from 2024-01-01.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_lu', 'Test 431 legal unit', 'Test 431 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_2tsdqp_lu_upload (valid_from, valid_to, tax_ident, name) VALUES
    ('2024-01-01', 'infinity', '425000001', 'Exists from 2024');
CALL worker.process_tasks(p_queue => 'import');

-- A file of legal unit updates without names: one inside the unit's life, one starting before it.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_lu_update', 'Test 431 legal unit updates without a name', 'Test 431 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_2tsdqp_lu_update_upload (valid_from, valid_to, tax_ident, birth_date) VALUES
    ('2025-01-01', 'infinity', '425000001', '2024-01-01'),
    ('2023-01-01', 'infinity', '425000001', '2023-01-01');
CALL worker.process_tasks(p_queue => 'import');

\echo "431.1 the legal unit job finishes without a processing error"
SELECT slug, state, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug = 'import_2tsdqp_lu_update';

\echo "431.2 the legal unit row starting before the unit is refused, naming the unit's first date; the other is used"
SELECT dt.row_id, dt.valid_from, dt.state, dt.action, e.key, e.value
FROM public.import_2tsdqp_lu_update_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "431.3 the legal unit's stored versions: its name kept, nothing stored before 2024-01-01"
SELECT lu.name, lu.valid_from, lu.valid_until, lu.birth_date
FROM public.legal_unit AS lu
JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
WHERE ei.ident = '425000001'
ORDER BY lu.valid_from;

-- An establishment of that legal unit, existing from 2024-01-01.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_es', 'Test 431 establishment', 'Test 431 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_2tsdqp_es_upload (valid_from, valid_to, tax_ident, legal_unit_tax_ident, name) VALUES
    ('2024-01-01', 'infinity', '425000101', '425000001', 'Establishment from 2024');
CALL worker.process_tasks(p_queue => 'import');

-- A file of establishment updates without a name and without the legal unit link.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_es_update', 'Test 431 establishment updates without a name or legal unit', 'Test 431 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_2tsdqp_es_update_upload (valid_from, valid_to, tax_ident, birth_date) VALUES
    ('2025-01-01', 'infinity', '425000101', '2024-01-01'),
    ('2023-01-01', 'infinity', '425000101', '2023-01-01');
CALL worker.process_tasks(p_queue => 'import');

\echo "431.4 the establishment job finishes without a processing error"
SELECT slug, state, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug = 'import_2tsdqp_es_update';

\echo "431.5 the establishment row starting before it is refused for its name and legal unit; the other is used"
SELECT dt.row_id, dt.valid_from, dt.state, dt.action, e.key, e.value
FROM public.import_2tsdqp_es_update_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "431.6 the establishment's stored versions: name and legal unit kept, nothing stored before 2024-01-01"
SELECT es.name, es.valid_from, es.valid_until, es.birth_date, lu_ei.ident AS legal_unit_tax_ident
FROM public.establishment AS es
JOIN public.external_ident AS ei ON ei.establishment_id = es.id
JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
LEFT JOIN public.external_ident AS lu_ei ON lu_ei.legal_unit_id = es.legal_unit_id AND lu_ei.type_id = eit.id
WHERE ei.ident = '425000101'
ORDER BY es.valid_from;

ROLLBACK;
