BEGIN;

\i test/setup.sql

-- dbmsxy (owner 2026-11-29 18:51): replace is folded into update. A job's strategy says only which units
-- it may touch (insert_only, update_only, insert_or_update); a data row's operation is insert or update.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

\echo "451.1 the strategies and row operations"
SELECT enum_range(NULL::public.import_strategy) AS strategies;
SELECT enum_range(NULL::public.import_row_operation_type) AS operations;

\echo "451.2 the shipped Unit Stats Update definitions update units that exist"
SELECT slug, strategy FROM public.import_definition WHERE slug LIKE 'generic_unit_stats_update%' ORDER BY slug;

CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
    SELECT id, p_slug, '2025-01-01', 'infinity', 'Test 451 ' || p_slug, 'never'
      FROM public.import_definition WHERE slug = p_definition;
END $$;

SELECT pg_temp.new_job('import_451_lu', 'legal_unit_job_provided');
SELECT column_name, use FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_451_lu'),
    p_column_names => ARRAY['tax_ident', 'name', 'sector_code', 'employees']);
INSERT INTO public.import_451_lu_upload (tax_ident, name, sector_code, employees) VALUES ('451000001', 'Unit One', '1110', '3');
CALL worker.process_tasks(p_queue => 'import');

\echo "451.3 a Unit Stats Update job changes the employees of the existing unit and refuses an unknown one"
SELECT pg_temp.new_job('import_451_stats', 'generic_unit_stats_update_job_provided');
SELECT slug, strategy FROM public.import_job WHERE slug = 'import_451_stats';
SELECT column_name, use FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_451_stats'),
    p_column_names => ARRAY['tax_ident', 'employees']);
INSERT INTO public.import_451_stats_upload (tax_ident, employees) VALUES ('451000001', '7'), ('451000099', '9');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_451_stats';
SELECT tax_ident_raw, operation, action, errors FROM public.import_451_stats_data ORDER BY row_id;
SELECT sfu.valid_from, sfu.value_int AS employees
  FROM public.stat_for_unit AS sfu
  JOIN public.stat_definition AS sd ON sd.id = sfu.stat_definition_id AND sd.code = 'employees'
  JOIN public.external_ident AS ei ON ei.legal_unit_id = sfu.legal_unit_id AND ei.ident = '451000001'
 ORDER BY sfu.valid_from;
SELECT count(*) AS units_451000099 FROM public.external_ident WHERE ident = '451000099';

\echo "451.4 a job's data table holds its row operation in import_row_operation_type"
SELECT a.atttypid::regtype AS operation_type
  FROM pg_attribute AS a
 WHERE a.attrelid = 'public.import_451_stats_data'::regclass AND a.attname = 'operation';

ROLLBACK;
