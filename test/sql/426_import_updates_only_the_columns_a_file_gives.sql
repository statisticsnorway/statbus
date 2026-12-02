BEGIN;

\i test/setup.sql

-- dbmsxy: an import job states the columns its file carries (public.import_job_column) before
-- its rows arrive. Processing writes only values those columns give, for every strategy, for
-- legal units and establishments: a column the file does not carry keeps the stored value. A
-- blank cell in a listed column keeps the stored value unless the job chooses to clear it
-- (import_job.empty_cells: patch keeps, upsert clears); to clear one column and keep another, the
-- file leaves the other out. A required value (name, status) is never cleared. Analysis counts the stored values a job clears (import_job.empty_cells_cleared_count).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- Each unit's timeline with every value an import can write, by its tax_ident.
CREATE FUNCTION pg_temp.lu_timeline(p_tax_ident_prefix text)
RETURNS TABLE (tax_ident text, valid_from date, valid_until date, name text, birth_date date, sector text,
               unit_size text, legal_form text, status text, data_source text)
LANGUAGE sql AS $$
    SELECT ei.ident, lu.valid_from, lu.valid_until, lu.name, lu.birth_date, s.code, us.code, lf.code, st.code, ds.code
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
      LEFT JOIN public.sector AS s ON s.id = lu.sector_id
      LEFT JOIN public.unit_size AS us ON us.id = lu.unit_size_id
      LEFT JOIN public.legal_form AS lf ON lf.id = lu.legal_form_id
      LEFT JOIN public.status AS st ON st.id = lu.status_id
      LEFT JOIN public.data_source AS ds ON ds.id = lu.data_source_id
     WHERE ei.ident LIKE p_tax_ident_prefix || '%'
     ORDER BY ei.ident, lu.valid_from;
$$;

CREATE FUNCTION pg_temp.es_timeline(p_tax_ident_prefix text)
RETURNS TABLE (tax_ident text, valid_from date, valid_until date, name text, birth_date date, sector text,
               unit_size text, status text, data_source text, legal_unit text)
LANGUAGE sql AS $$
    SELECT ei.ident, es.valid_from, es.valid_until, es.name, es.birth_date, s.code, us.code, st.code, ds.code,
           (SELECT lei.ident FROM public.external_ident AS lei
              JOIN public.external_ident_type AS leit ON leit.id = lei.type_id AND leit.code = 'tax_ident'
             WHERE lei.legal_unit_id = es.legal_unit_id)
      FROM public.establishment AS es
      JOIN public.external_ident AS ei ON ei.establishment_id = es.id
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
      LEFT JOIN public.sector AS s ON s.id = es.sector_id
      LEFT JOIN public.unit_size AS us ON us.id = es.unit_size_id
      LEFT JOIN public.status AS st ON st.id = es.status_id
      LEFT JOIN public.data_source AS ds ON ds.id = es.data_source_id
     WHERE ei.ident LIKE p_tax_ident_prefix || '%'
     ORDER BY ei.ident, es.valid_from;
$$;

-- A job on a job-provided definition, with its strategy, valid from p_from.
CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_strategy public.import_strategy, p_from date)
RETURNS void LANGUAGE sql AS $$
    -- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
    SELECT set_config('test.user_role_426', current_user, true), set_config('role', 'postgres', true);
    UPDATE public.import_definition SET strategy = p_strategy WHERE slug = p_definition;
    SELECT set_config('role', current_setting('test.user_role_426'), true);
    -- This test states each job's columns itself, as production does; test/setup.sql would list them all.
    SELECT set_config('test.upload_columns_default', 'off', true);
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
    SELECT id, p_slug, p_from, 'infinity', 'Test 426 (dbmsxy)', 'never'
      FROM public.import_definition WHERE slug = p_definition;
    SELECT set_config('test.upload_columns_default', 'on', true);
$$;

\echo "426.1 an upload is refused until the job states its file's columns, with how to state them"
SELECT pg_temp.new_job('import_426_refused', 'legal_unit_job_provided', 'insert_or_update', '2024-01-01');
SELECT j.empty_cells, count(jc.*) AS columns_stated
  FROM public.import_job AS j LEFT JOIN public.import_job_column AS jc ON jc.job_id = j.id
 WHERE j.slug = 'import_426_refused' GROUP BY j.empty_cells;
SAVEPOINT refused;
\set ON_ERROR_STOP off
\set VERBOSITY default
INSERT INTO public.import_426_refused_upload (tax_ident, name) VALUES ('426000000', 'Refused');
ROLLBACK TO SAVEPOINT refused;
\set VERBOSITY terse
\set ON_ERROR_STOP on
\echo "426.4 once the columns are stated, the rows go in"
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_refused'), p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_426_refused_upload (tax_ident, name) VALUES ('426000000', 'Refused no more');
SELECT state, total_rows FROM public.import_job WHERE slug = 'import_426_refused';
ROLLBACK TO SAVEPOINT refused;

-- Base units: one legal unit per strategy test, every value set, valid from 2024-01-01.
SELECT pg_temp.new_job('import_426_lu_base', 'legal_unit_job_provided', 'insert_or_update', '2024-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_base'), p_column_names => ARRAY['tax_ident', 'name', 'birth_date', 'sector_code', 'unit_size_code', 'legal_form_code', 'status_code', 'data_source_code']);
INSERT INTO public.import_426_lu_base_upload (tax_ident, name, birth_date, sector_code, unit_size_code, legal_form_code, status_code, data_source_code)
SELECT t, 'LU ' || t, '2000-01-01', '1110', 'sml', 'AS', 'passive', 'brreg'
  FROM unnest(ARRAY['426100001', '426100002', '426100003', '426100004', '426100006', '426100007', '426100008', '426100009', '426100010']) AS t;

-- Establishments of 426100001, one per strategy test.
SELECT pg_temp.new_job('import_426_es_base', 'establishment_for_lu_job_provided', 'insert_or_update', '2024-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_base'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'birth_date', 'unit_size_code', 'status_code', 'data_source_code']);
INSERT INTO public.import_426_es_base_upload (tax_ident, legal_unit_tax_ident, name, birth_date, unit_size_code, status_code, data_source_code)
SELECT t, '426100001', 'ES ' || t, '2001-01-01', 'sml', 'passive', 'brreg'
  FROM unnest(ARRAY['426200001', '426200002', '426200003', '426200004', '426200006', '426200007', '426200008']) AS t;

\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT slug, state, error_count FROM public.import_job WHERE slug LIKE 'import_426_%' ORDER BY slug;

-- One update per strategy, from 2025-01-01: the file carries tax_ident, unit_size_code (filled)
-- and sector_code (blank); a strategy that may insert also carries the name (dbmsxy rule 3,
-- admin.import_job_check_file_requires), here as stored. The job keeps blanks (the default).
-- Only unit_size changes; sector, and every column the file does not carry (birth_date,
-- legal_form, status, data_source), stay.
SELECT pg_temp.new_job('import_426_lu_ioupd', 'legal_unit_job_provided', 'insert_or_update', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_ioupd'), p_column_names => ARRAY['tax_ident', 'name', 'unit_size_code', 'sector_code']);
INSERT INTO public.import_426_lu_ioupd_upload (tax_ident, name, unit_size_code, sector_code) VALUES ('426100001', 'LU 426100001', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_lu_iorep', 'legal_unit_job_provided', 'insert_or_replace', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_iorep'), p_column_names => ARRAY['tax_ident', 'name', 'unit_size_code', 'sector_code']);
INSERT INTO public.import_426_lu_iorep_upload (tax_ident, name, unit_size_code, sector_code) VALUES ('426100002', 'LU 426100002', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_lu_updonly', 'legal_unit_job_provided', 'update_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_updonly'), p_column_names => ARRAY['tax_ident', 'unit_size_code', 'sector_code']);
INSERT INTO public.import_426_lu_updonly_upload (tax_ident, unit_size_code, sector_code) VALUES ('426100003', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_lu_reponly', 'legal_unit_job_provided', 'replace_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_reponly'), p_column_names => ARRAY['tax_ident', 'unit_size_code', 'sector_code']);
INSERT INTO public.import_426_lu_reponly_upload (tax_ident, unit_size_code, sector_code) VALUES ('426100004', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
-- insert_only: the existing unit is skipped (unchanged); a new unit takes the analysed values,
-- the default status included, and nothing for columns the file does not carry.
SELECT pg_temp.new_job('import_426_lu_insonly', 'legal_unit_job_provided', 'insert_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_insonly'), p_column_names => ARRAY['tax_ident', 'name', 'unit_size_code', 'sector_code']);
INSERT INTO public.import_426_lu_insonly_upload (tax_ident, name, unit_size_code, sector_code) VALUES
    ('426100001', 'LU 426100001 renamed', 'tny', ''),
    ('426100005', 'LU 426100005 new', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o

\echo "426.5 legal units: per strategy, only unit_size changes from 2025-01-01; the blank sector and every unlisted column stay"
\echo "      (426100001 insert_or_update, 2 insert_or_replace, 3 update_only, 4 replace_only; 426100005 new by insert_only)"
SELECT * FROM pg_temp.lu_timeline('42610000');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug LIKE 'import_426_lu_%' ORDER BY slug;
SELECT dt.tax_ident_raw, dt.action, dt.errors FROM public.import_426_lu_insonly_data AS dt ORDER BY dt.row_id;

-- Establishments: the same, the file also carries the legal unit it belongs to; a formal
-- establishment has no sector (its enterprise does), so the blank cell is birth_date.
SELECT pg_temp.new_job('import_426_es_ioupd', 'establishment_for_lu_job_provided', 'insert_or_update', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_ioupd'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'unit_size_code', 'birth_date']);
INSERT INTO public.import_426_es_ioupd_upload (tax_ident, legal_unit_tax_ident, name, unit_size_code, birth_date) VALUES ('426200001', '426100001', 'ES 426200001', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_iorep', 'establishment_for_lu_job_provided', 'insert_or_replace', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_iorep'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'unit_size_code', 'birth_date']);
INSERT INTO public.import_426_es_iorep_upload (tax_ident, legal_unit_tax_ident, name, unit_size_code, birth_date) VALUES ('426200002', '426100001', 'ES 426200002', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_updonly', 'establishment_for_lu_job_provided', 'update_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_updonly'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'unit_size_code', 'birth_date']);
INSERT INTO public.import_426_es_updonly_upload (tax_ident, legal_unit_tax_ident, unit_size_code, birth_date) VALUES ('426200003', '426100001', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_reponly', 'establishment_for_lu_job_provided', 'replace_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_reponly'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'unit_size_code', 'birth_date']);
INSERT INTO public.import_426_es_reponly_upload (tax_ident, legal_unit_tax_ident, unit_size_code, birth_date) VALUES ('426200004', '426100001', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_insonly', 'establishment_for_lu_job_provided', 'insert_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_insonly'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'name', 'unit_size_code', 'birth_date']);
INSERT INTO public.import_426_es_insonly_upload (tax_ident, legal_unit_tax_ident, name, unit_size_code, birth_date) VALUES
    ('426200001', '426100001', 'ES 426200001 renamed', 'tny', ''),
    ('426200005', '426100001', 'ES 426200005 new', 'lrg', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o

\echo "426.6 establishments: per strategy, only unit_size changes from 2025-01-01; the blank birth_date and every unlisted column stay"
\echo "      (426200001 insert_or_update, 2 insert_or_replace, 3 update_only, 4 replace_only; 426200005 new by insert_only)"
SELECT * FROM pg_temp.es_timeline('42620000');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug LIKE 'import_426_es_%' ORDER BY slug;

-- Blank cells: patch (status blank and listed), upsert, upsert without a column; legal units 426100006-9.
-- 426100006 patch: a blank status_code and sector_code keep the stored passive and 1110.
SELECT pg_temp.new_job('import_426_lu_patch', 'legal_unit_job_provided', 'update_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_patch'), p_column_names => ARRAY['tax_ident', 'status_code', 'sector_code', 'unit_size_code']);
INSERT INTO public.import_426_lu_patch_upload (tax_ident, status_code, sector_code, unit_size_code) VALUES ('426100006', '', '', 'lrg');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
-- Each clearing job stops for review after analysis, which shows the count, then is approved.
CREATE TEMP TABLE reviewed (slug text, state public.import_job_state, empty_cells public.import_empty_cells, empty_cells_cleared_count integer);
CREATE PROCEDURE pg_temp.review_then_process(p_slug text) LANGUAGE sql AS $$
    UPDATE public.import_job SET review = 'always' WHERE slug = p_slug;
    CALL worker.process_tasks(p_queue => 'import');
    INSERT INTO pg_temp.reviewed SELECT slug, state, empty_cells, empty_cells_cleared_count FROM public.import_job WHERE slug = p_slug;
    UPDATE public.import_job SET state = 'approved' WHERE slug = p_slug AND state = 'waiting_for_review';
    CALL worker.process_tasks(p_queue => 'import');
$$;

-- 426100007 upsert: blank sector_code, birth_date and status_code; sector and birth_date are
-- cleared, status is required and stays; legal_form (unlisted) stays.
SELECT pg_temp.new_job('import_426_lu_upsert', 'legal_unit_job_provided', 'update_only', '2025-01-01');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_426_lu_upsert';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_upsert'), p_column_names => ARRAY['tax_ident', 'status_code', 'sector_code', 'birth_date', 'unit_size_code']);
INSERT INTO public.import_426_lu_upsert_upload (tax_ident, status_code, sector_code, birth_date, unit_size_code) VALUES ('426100007', '', '', '', 'lrg');
\o /dev/null
CALL pg_temp.review_then_process('import_426_lu_upsert');
\o
-- 426100008 upsert, the file without birth_date: the blank sector_code clears; birth_date keeps.
SELECT pg_temp.new_job('import_426_lu_upsert_part', 'legal_unit_job_provided', 'update_only', '2025-01-01');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_426_lu_upsert_part';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_upsert_part'), p_column_names => ARRAY['tax_ident', 'sector_code', 'unit_size_code']);
INSERT INTO public.import_426_lu_upsert_part_upload (tax_ident, sector_code, unit_size_code) VALUES ('426100008', '', 'lrg');
\o /dev/null
CALL pg_temp.review_then_process('import_426_lu_upsert_part');
\o
-- 426100009 upsert, every listed cell filled: nothing to clear.
SELECT pg_temp.new_job('import_426_lu_upsert_filled', 'legal_unit_job_provided', 'update_only', '2025-01-01');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_426_lu_upsert_filled';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_upsert_filled'), p_column_names => ARRAY['tax_ident', 'sector_code', 'unit_size_code']);
INSERT INTO public.import_426_lu_upsert_filled_upload (tax_ident, sector_code, unit_size_code) VALUES ('426100009', '1120', 'lrg');
\o /dev/null
CALL pg_temp.review_then_process('import_426_lu_upsert_filled');
\o

\echo "426.7 analysis counts the stored values each job would clear, at review before processing"
\echo "      (upsert: sector, birth_date and the empty status of 426100007 = 3; upsert without birth_date: sector of 426100008 = 1; filled: 0)"
SELECT * FROM pg_temp.reviewed ORDER BY slug;

\echo "426.8 patch and upsert from 2025-01-01: patch changes only unit_size, status stays passive;"
\echo "      upsert empties sector and birth_date, and its empty status returns to the default (active); upsert without birth_date"
\echo "      empties only sector; upsert with filled cells sets the new sector"
SELECT * FROM pg_temp.lu_timeline('42610000') WHERE tax_ident IN ('426100006', '426100007', '426100008', '426100009');
SELECT slug, state, error_count FROM public.import_job WHERE slug IN ('import_426_lu_patch', 'import_426_lu_upsert', 'import_426_lu_upsert_filled', 'import_426_lu_upsert_part') ORDER BY slug;

-- Establishments: 426200006 upsert, a blank birth_date is cleared and a blank status returns to the default;
-- 426200007 upsert without birth_date, the blank unit_size clears and birth_date keeps;
-- 426200008 patch, a blank status stays passive.
SELECT pg_temp.new_job('import_426_es_upsert', 'establishment_for_lu_job_provided', 'update_only', '2025-01-01');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_426_es_upsert';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_upsert'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'unit_size_code', 'birth_date', 'status_code']);
INSERT INTO public.import_426_es_upsert_upload (tax_ident, legal_unit_tax_ident, unit_size_code, birth_date, status_code) VALUES ('426200006', '426100001', 'lrg', '', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_upsert_part', 'establishment_for_lu_job_provided', 'update_only', '2025-01-01');
UPDATE public.import_job SET empty_cells = 'upsert' WHERE slug = 'import_426_es_upsert_part';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_upsert_part'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'unit_size_code']);
INSERT INTO public.import_426_es_upsert_part_upload (tax_ident, legal_unit_tax_ident, unit_size_code) VALUES ('426200007', '426100001', '');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT pg_temp.new_job('import_426_es_patch', 'establishment_for_lu_job_provided', 'update_only', '2025-01-01');
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_es_patch'), p_column_names => ARRAY['tax_ident', 'legal_unit_tax_ident', 'status_code', 'unit_size_code']);
INSERT INTO public.import_426_es_patch_upload (tax_ident, legal_unit_tax_ident, status_code, unit_size_code) VALUES ('426200008', '426100001', '', 'lrg');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o

\echo "426.9 establishments: upsert empties birth_date (the empty status returns to active), upsert without birth_date empties only unit_size, patch keeps a blank status"
SELECT * FROM pg_temp.es_timeline('42620000') WHERE tax_ident IN ('426200006', '426200007', '426200008');
SELECT slug, state, error_count, empty_cells_cleared_count FROM public.import_job WHERE slug IN ('import_426_es_patch', 'import_426_es_upsert', 'import_426_es_upsert_part') ORDER BY slug;

-- A row that reaches before the unit's first date and gives no status: the stretch the merge
-- adds takes the default status (the column default, owner 2026-12-01 14:09); the stored stretch
-- keeps its values.
SELECT pg_temp.new_job('import_426_lu_before', 'legal_unit_job_provided', 'insert_or_update', '2023-06-01');
UPDATE public.import_job SET edit_comment = 'Test 426 before the unit existed' WHERE slug = 'import_426_lu_before';
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_lu_before'), p_column_names => ARRAY['tax_ident', 'name', 'unit_size_code']);
INSERT INTO public.import_426_lu_before_upload (tax_ident, name, unit_size_code) VALUES ('426100010', 'LU 426100010 renamed', 'lrg');
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o

\echo "426.10 a row from before the unit existed, without status: the added stretch takes the default status"
\echo "       (active, the column default; the stored stretch stays passive); from 2024-01-01 only the name and unit_size it gives change"
SELECT * FROM pg_temp.lu_timeline('426100010');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_426_lu_before';
\echo "426.11 every stretch the job wrote, the one it added included, names this job's edit"
SELECT lu.valid_from, lu.valid_until, lu.edit_comment
  FROM public.legal_unit AS lu
  JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id AND ei.ident = '426100010'
 ORDER BY lu.valid_from;

-- The real path, without test/setup.sql's default: the trigger that lists every column is off
-- for this job, as production has no default; its rows are refused until it states its columns.
SET LOCAL test.upload_columns_default = 'off';
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_426_real_path', '2025-01-01', 'infinity', 'Test 426 (dbmsxy)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
RESET test.upload_columns_default;
\echo "426.12 a job created without the test default states no columns and its rows are refused"
SELECT j.slug, count(jc.*) AS columns_stated
  FROM public.import_job AS j LEFT JOIN public.import_job_column AS jc ON jc.job_id = j.id
 WHERE j.slug = 'import_426_real_path' GROUP BY j.slug;
SAVEPOINT real_path;
\set ON_ERROR_STOP off
INSERT INTO public.import_426_real_path_upload (tax_ident, name) VALUES ('426000099', 'Real path');
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT real_path;
\echo "426.13 once stated, the rows are accepted"
SELECT count(*) AS columns_stated FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_426_real_path'), p_column_names => ARRAY['tax_ident', 'name']);
INSERT INTO public.import_426_real_path_upload (tax_ident, name) VALUES ('426000099', 'Real path');
SELECT slug, state, total_rows FROM public.import_job WHERE slug = 'import_426_real_path';

ROLLBACK;
