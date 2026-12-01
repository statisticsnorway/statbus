BEGIN;

\i test/setup.sql

-- 2tsdqp: a row for an existing unit whose period reaches a stretch the unit has no stored version
-- for (a gap between its versions, or after its last one) asks the merge (insert_or_update =
-- MERGE_ENTITY_PATCH) to create the unit there from the file's columns alone. Analysis refuses such
-- a row when it lacks what a new version needs (a name; for an establishment also its legal unit),
-- naming the stretch. Test 431 covers a row that starts before the unit's first version. Inside the
-- stored versions a missing column keeps the stored value.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- Legal units: 432000001 stored Jan-Mar and from July (no version April-June),
-- 432000002 stored Jan-Mar only, 432000003 stored from January on.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_gap_lu', 'Test 432 legal units', 'Test 432 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_2tsdqp_gap_lu_upload (valid_from, valid_to, tax_ident, name) VALUES
    ('2023-01-01', '2023-03-31', '432000001', 'With a gap'),
    ('2023-07-01', 'infinity',   '432000001', 'With a gap'),
    ('2023-01-01', '2023-03-31', '432000002', 'Ends in March'),
    ('2023-01-01', 'infinity',   '432000003', 'From January on');
CALL worker.process_tasks(p_queue => 'import');

-- Updates without a name.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_gap_lu_update', 'Test 432 legal unit updates without a name', 'Test 432 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_2tsdqp_gap_lu_update_upload (valid_from, valid_to, tax_ident, birth_date) VALUES
    ('2023-03-01', '2023-08-31', '432000001', '2020-01-01'),
    ('2023-03-01', 'infinity',   '432000002', '2020-01-01'),
    ('2023-05-01', 'infinity',   '432000003', '2020-01-01');
CALL worker.process_tasks(p_queue => 'import');

\echo "432.1 the legal unit job finishes without a processing error"
SELECT slug, state, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug = 'import_2tsdqp_gap_lu_update';

\echo "432.2 rows reaching a stretch without a stored version are refused, naming the stretch; the row inside is used"
SELECT dt.row_id, dt.tax_ident_raw, dt.state, dt.action, e.key, e.value
FROM public.import_2tsdqp_gap_lu_update_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "432.3 the legal units' stored versions: names kept, the gap and the end unchanged"
SELECT ei.ident, lu.name, lu.valid_from, lu.valid_until, lu.birth_date
FROM public.legal_unit AS lu
JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
WHERE ei.ident LIKE '4320000%'
ORDER BY ei.ident, lu.valid_from;

-- An establishment of 432000003 stored January-March.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_gap_es', 'Test 432 establishment', 'Test 432 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_2tsdqp_gap_es_upload (valid_from, valid_to, tax_ident, legal_unit_tax_ident, name) VALUES
    ('2023-01-01', '2023-03-31', '432000101', '432000003', 'Establishment Jan-Mar');
CALL worker.process_tasks(p_queue => 'import');

-- An update reaching past March, without a name or legal unit.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_2tsdqp_gap_es_update', 'Test 432 establishment update without a name or legal unit', 'Test 432 (2tsdqp)', 'never'
FROM public.import_definition WHERE slug = 'establishment_for_lu_source_dates';
INSERT INTO public.import_2tsdqp_gap_es_update_upload (valid_from, valid_to, tax_ident, birth_date) VALUES
    ('2023-03-01', '2023-06-30', '432000101', '2020-01-01');
CALL worker.process_tasks(p_queue => 'import');

\echo "432.4 the establishment job finishes without a processing error"
SELECT slug, state, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug = 'import_2tsdqp_gap_es_update';

\echo "432.5 the establishment row reaching past its last version is refused for its name and legal unit"
SELECT dt.row_id, dt.state, dt.action, e.key, e.value
FROM public.import_2tsdqp_gap_es_update_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "432.6 the establishment's stored versions are unchanged"
SELECT es.name, es.valid_from, es.valid_until, es.birth_date
FROM public.establishment AS es
JOIN public.external_ident AS ei ON ei.establishment_id = es.id
JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
WHERE ei.ident = '432000101'
ORDER BY es.valid_from;

ROLLBACK;
