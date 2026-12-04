BEGIN;
\i test/setup.sql

\echo "Test 464: a failed job's identifier clashes are told apart from its other errors and downloaded as a"
\echo "correction file; an identifier_correction job changes, swaps and removes stored identifiers with a"
\echo "note on each unit; the failed job then imports when run again (6xfw8b)."

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

\echo "464.1 ALFA, BETA, GAMMA, DELTA, EPSILON and ZETA AS, each with a stat_ident and a tax_ident, and a note on ALFA AS"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_464_lu', 'Test 464 legal units', 'Test 464', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_lu'),
    p_column_names => ARRAY['valid_from', 'valid_to', 'stat_ident', 'tax_ident', 'name']);
INSERT INTO public.import_464_lu_upload (valid_from, valid_to, stat_ident, tax_ident, name) VALUES
    ('2024-01-01', 'infinity', 'S-ALFA',  '464000001', 'ALFA AS'),
    ('2024-01-01', 'infinity', 'S-BETA',  '464000002', 'BETA AS'),
    ('2024-01-01', 'infinity', 'S-GAMMA', '464000003', 'GAMMA AS'),
    ('2024-01-01', 'infinity', 'S-DELTA', '464000004', 'DELTA AS'),
    ('2024-01-01', 'infinity', 'S-EPSILON', '464000005', 'EPSILON AS'),
    ('2024-01-01', 'infinity', 'S-ZETA',  '464000006', 'ZETA AS');
CALL worker.process_tasks(p_queue => 'import');
INSERT INTO public.unit_notes (legal_unit_id, notes)
SELECT id, 'Founded by the fishermen of the harbour.' FROM public.legal_unit WHERE name = 'ALFA AS';

-- The stored identifiers of the four units, by unit name.
CREATE FUNCTION pg_temp.idents() RETURNS TABLE (unit text, code text, ident text) LANGUAGE sql AS $$
    SELECT DISTINCT lu.name::text, eit.code::text, ei.ident::text
      FROM public.external_ident AS ei
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id
      JOIN public.legal_unit AS lu ON lu.id = ei.legal_unit_id
     WHERE lu.name IN ('ALFA AS', 'BETA AS', 'GAMMA AS', 'DELTA AS', 'EPSILON AS', 'ZETA AS')
     ORDER BY 1, 2;
$$;
SELECT * FROM pg_temp.idents();

\echo "464.2 next year's file: ALFA AS's tax_ident changed (a clash), BETA AS's row carries ALFA AS's old"
\echo "tax_ident (a clash), GAMMA AS has a bad date (another error), ZETA AS is fine"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_464_next', 'Test 464 next year', 'Test 464', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_next'),
    p_column_names => ARRAY['valid_from', 'valid_to', 'stat_ident', 'tax_ident', 'name']);
INSERT INTO public.import_464_next_upload (valid_from, valid_to, stat_ident, tax_ident, name) VALUES
    ('2025-01-01', 'infinity', 'S-ALFA',  '464000009', 'ALFA AS'),
    ('2025-01-01', 'infinity', 'S-BETA',  '464000001', 'BETA AS'),
    ('2025-13-01', 'infinity', 'S-GAMMA', '464000003', 'GAMMA AS'),
    ('2025-01-01', 'infinity', 'S-ZETA',  '464000006', 'ZETA AS NEW NAME');
CALL worker.process_tasks(p_queue => 'import');
SELECT row_id, stat_ident_raw, action, errors <> '{}'::jsonb AS has_errors
  FROM public.import_464_next_data ORDER BY row_id;

\echo "464.3 the clashes: each stored and uploaded value, on the unit the row's first identifier names"
SELECT row_id, unit_type, name, identifiers, clashes
  FROM public.import_job_identifier_clashes((SELECT id FROM public.import_job WHERE slug = 'import_464_next'))
 ORDER BY row_id;
\echo "The correction file's header: only the clashing identifier type gets its three columns"
SELECT public.import_job_identifier_clash_columns((SELECT id FROM public.import_job WHERE slug = 'import_464_next')) AS header;
\echo "The job's counts: identifier clashes and the other errors"
SELECT j.error_count, j.identifier_clash_count FROM public.import_job AS j WHERE j.slug = 'import_464_next';
\echo "The file's lines"
SELECT row_id, line FROM public.import_job_identifier_clash_file((SELECT id FROM public.import_job WHERE slug = 'import_464_next'));

\echo "464.4 a correction job: ALFA AS takes 464000009 and BETA AS ALFA AS's old 464000001; DELTA AS and"
\echo "EPSILON AS swap theirs. Five rows fail: no new value, no note, a wrong existing value, a wrong"
\echo "unit_type, a value a unit outside the job holds"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_464_fix', 'Test 464 correction', 'Test 464', 'never'
FROM public.import_definition WHERE slug = 'identifier_correction';
SELECT d.mode, j.strategy, j.empty_cells FROM public.import_job AS j
  JOIN public.import_definition AS d ON d.id = j.definition_id WHERE j.slug = 'import_464_fix';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_fix'),
    p_column_names => ARRAY['failed_row', 'unit_type', 'name', 'stat_ident', 'tax_ident_existing', 'tax_ident_upload', 'tax_ident', 'notes']);
SELECT column_name, use FROM public.import_job_column AS jc
  JOIN public.import_job AS j ON j.id = jc.job_id WHERE j.slug = 'import_464_fix' ORDER BY jc.ordinal;
INSERT INTO public.import_464_fix_upload (failed_row, unit_type, name, stat_ident, tax_ident_existing, tax_ident_upload, tax_ident, notes) VALUES
    ('1', 'legal_unit', 'ALFA AS',    'S-ALFA',    '464000001', '464000009', '464000009', 'New tax number from the register letter of 2025.'),
    ('2', 'legal_unit', 'BETA AS',    'S-BETA',    '464000002', '464000001', '464000001', 'Took over the tax number ALFA AS had by mistake.'),
    ('',  'legal_unit', 'DELTA AS',   'S-DELTA',   '464000004', '',          '464000005', 'Swapped with EPSILON AS: mixed up in 2024.'),
    ('',  'legal_unit', 'EPSILON AS', 'S-EPSILON', '464000005', '',          '464000004', 'Swapped with DELTA AS: mixed up in 2024.'),
    ('',  'legal_unit', 'GAMMA AS',   'S-GAMMA',   '464000003', '',          '',          'Not decided yet.'),
    ('',  'legal_unit', 'GAMMA AS',   'S-GAMMA',   '464000003', '',          '464000007', ''),
    ('',  'legal_unit', 'GAMMA AS',   'S-GAMMA',   '464000099', '',          '464000007', 'Wrong existing value.'),
    ('',  'establishment', 'GAMMA AS', 'S-GAMMA',  '464000003', '',          '464000007', 'Wrong unit type.'),
    ('',  'legal_unit', 'GAMMA AS',   'S-GAMMA',   '464000003', '',          '464000006', 'ZETA AS holds it.');
CALL worker.process_tasks(p_queue => 'import');
SELECT row_id, action, errors FROM public.import_464_fix_data ORDER BY row_id;
SELECT * FROM pg_temp.idents();
\echo "Each changed unit's notes keep what was there and add the change and why"
SELECT lu.name, un.notes
  FROM public.unit_notes AS un JOIN public.legal_unit AS lu ON lu.id = un.legal_unit_id
 WHERE lu.name IN ('ALFA AS', 'BETA AS', 'GAMMA AS', 'DELTA AS', 'EPSILON AS')
 GROUP BY lu.name, un.notes ORDER BY lu.name;

\echo "464.5 Advanced, Empty clears: an empty new value removes GAMMA AS's tax_ident, with a note"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review, empty_cells)
SELECT id, 'import_464_clear', 'Test 464 removal', 'Test 464', 'never', 'upsert'
FROM public.import_definition WHERE slug = 'identifier_correction';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_clear'),
    p_column_names => ARRAY['unit_type', 'stat_ident', 'tax_ident_existing', 'tax_ident', 'notes']);
INSERT INTO public.import_464_clear_upload (unit_type, stat_ident, tax_ident_existing, tax_ident, notes) VALUES
    ('legal_unit', 'S-GAMMA', '464000003', '', 'tax_ident belonged to another company.');
CALL worker.process_tasks(p_queue => 'import');
SELECT row_id, action, errors FROM public.import_464_clear_data ORDER BY row_id;
SELECT * FROM pg_temp.idents() WHERE unit = 'GAMMA AS';
SELECT lu.name, un.notes FROM public.unit_notes AS un JOIN public.legal_unit AS lu ON lu.id = un.legal_unit_id
 WHERE lu.name = 'GAMMA AS' GROUP BY lu.name, un.notes;

\echo "464.6 a file without an _existing and new value pair is refused at its header"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_464_nopair', 'Test 464 no pair', 'Test 464', 'never'
FROM public.import_definition WHERE slug = 'identifier_correction';
SAVEPOINT before_nopair;
\set ON_ERROR_STOP off
SELECT count(*) FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_nopair'),
    p_column_names => ARRAY['unit_type', 'stat_ident', 'tax_ident', 'notes']);
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT before_nopair;

\echo "464.7 the failed job run again (clone settings and upload): ALFA AS and BETA AS now import"
SELECT (public.import_job_clone_settings_and_upload(
    (SELECT id FROM public.import_job WHERE slug = 'import_464_next'), 'import_464_rerun')).slug;
CALL worker.process_tasks(p_queue => 'import');
SELECT row_id, stat_ident_raw, tax_ident_raw, action, errors
  FROM public.import_464_rerun_data ORDER BY row_id;

\echo "464.8 the demo file app/public/demo/identifier_correction_demo.csv, under Empty clears, on the first four demo legal units: a change, a swap and a removal"
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_464_demo_lu', 'Test 464 demo legal units', 'Test 464', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_demo_lu'),
    p_column_names => ARRAY['valid_from', 'valid_to', 'stat_ident', 'tax_ident', 'name']);
INSERT INTO public.import_464_demo_lu_upload (valid_from, valid_to, stat_ident, tax_ident, name) VALUES
    ('2024-01-01', 'infinity', '1', '2212760144', 'NILE PEARL WATER'),
    ('2024-01-01', 'infinity', '2', '2812760140', 'EQUATOR GLOBE SOLUTIONS'),
    ('2024-01-01', 'infinity', '3', '2212760084', 'EQUATOR CIRCLE CONSTRUCTION'),
    ('2024-01-01', 'infinity', '4', '2612760138', 'LIRA FRESH FRUIT EXPORTERS');
CALL worker.process_tasks(p_queue => 'import');
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review, empty_cells)
SELECT id, 'import_464_demo', 'Test 464 demo correction', 'Test 464', 'never', 'upsert'
FROM public.import_definition WHERE slug = 'identifier_correction';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_464_demo'),
    p_column_names => ARRAY['failed_row', 'unit_type', 'name', 'stat_ident', 'tax_ident_existing', 'tax_ident_upload', 'tax_ident', 'notes']);
\copy public.import_464_demo_upload(failed_row, unit_type, name, stat_ident, tax_ident_existing, tax_ident_upload, tax_ident, notes) FROM 'app/public/demo/identifier_correction_demo.csv' WITH (FORMAT csv, HEADER true);
CALL worker.process_tasks(p_queue => 'import');
SELECT row_id, action, errors FROM public.import_464_demo_data ORDER BY row_id;
SELECT DISTINCT lu.name, eit.code, ei.ident
  FROM public.external_ident AS ei
  JOIN public.external_ident_type AS eit ON eit.id = ei.type_id
  JOIN public.legal_unit AS lu ON lu.id = ei.legal_unit_id
 WHERE lu.name IN ('NILE PEARL WATER', 'EQUATOR GLOBE SOLUTIONS', 'EQUATOR CIRCLE CONSTRUCTION', 'LIRA FRESH FRUIT EXPORTERS')
 ORDER BY lu.name, eit.code;
SELECT DISTINCT lu.name, un.notes FROM public.unit_notes AS un JOIN public.legal_unit AS lu ON lu.id = un.legal_unit_id
 WHERE lu.name IN ('NILE PEARL WATER', 'EQUATOR GLOBE SOLUTIONS', 'EQUATOR CIRCLE CONSTRUCTION', 'LIRA FRESH FRUIT EXPORTERS')
 ORDER BY lu.name;

\echo "464.9 on the unit's page (public.external_ident_correct): a change with a note says why, one without says who; a removal keeps one identifier; another unit's value is refused"
SELECT public.external_ident_correct('legal_unit', (SELECT id FROM public.legal_unit WHERE name = 'NILE PEARL WATER' LIMIT 1),
                                     'tax_ident', '2212760111', 'Register letter of 2026.') AS line;
SELECT public.external_ident_correct('legal_unit', (SELECT id FROM public.legal_unit WHERE name = 'NILE PEARL WATER' LIMIT 1),
                                     'tax_ident', '2212760122', '') AS line;
SELECT public.external_ident_correct('legal_unit', (SELECT id FROM public.legal_unit WHERE name = 'NILE PEARL WATER' LIMIT 1),
                                     'tax_ident', '2212760122', NULL) AS unchanged;
SAVEPOINT before_refused;
\set ON_ERROR_STOP off
SELECT public.external_ident_correct('legal_unit', (SELECT id FROM public.legal_unit WHERE name = 'NILE PEARL WATER' LIMIT 1),
                                     'tax_ident', '2212760084', 'Taken by EQUATOR GLOBE SOLUTIONS.');
ROLLBACK TO SAVEPOINT before_refused;
SELECT public.external_ident_correct('legal_unit', (SELECT id FROM public.legal_unit WHERE name = 'LIRA FRESH FRUIT EXPORTERS' LIMIT 1),
                                     'stat_ident', '', 'Its last identifier.');
ROLLBACK TO SAVEPOINT before_refused;
\set ON_ERROR_STOP on
SELECT DISTINCT eit.code, ei.ident, ei.edit_comment
  FROM public.external_ident AS ei
  JOIN public.external_ident_type AS eit ON eit.id = ei.type_id
  JOIN public.legal_unit AS lu ON lu.id = ei.legal_unit_id
 WHERE lu.name = 'NILE PEARL WATER' ORDER BY eit.code;
SELECT DISTINCT un.notes FROM public.unit_notes AS un JOIN public.legal_unit AS lu ON lu.id = un.legal_unit_id
 WHERE lu.name = 'NILE PEARL WATER';

ROLLBACK;
