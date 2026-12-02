BEGIN;

\i test/setup.sql

-- bsxvn7 (owner 2026-12-01 22:37, 22:53): each row of an import job gets a data source. The file's own
-- data_source_code wins; the job's chosen data source (import_job.default_data_source_code) fills an
-- empty cell, and every row when the file has no data source column, as the job's dates fill an empty
-- valid_from. A row so given a data source writes it like any other value: the unit's stored data
-- source is replaced for the row's period. Only processed rows take effect.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_from date, p_columns text[], p_data_source text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review,
                                   default_data_source_code)
    SELECT id, p_slug, p_from, 'infinity', 'Test 447 ' || p_slug, 'never', p_data_source
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
END $$;

-- A legal unit's data source from 2025-01-01 on.
CREATE FUNCTION pg_temp.lu(p_tax_ident text)
RETURNS TABLE (valid_from date, name text, data_source text)
LANGUAGE sql AS $$
    SELECT lu.valid_from, lu.name, ds.code
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id AND ei.ident = p_tax_ident
      LEFT JOIN public.data_source AS ds ON ds.id = lu.data_source_id
     WHERE lu.valid_until > '2025-01-01'
     ORDER BY lu.valid_from;
$$;

\echo "447.1 three legal units from 2025-01-01: one with data source skatt, two without"
SELECT pg_temp.new_job('import_447_base', '2025-01-01', ARRAY['tax_ident', 'name', 'data_source_code'], NULL);
INSERT INTO public.import_447_base_upload (tax_ident, name, data_source_code) VALUES
    ('447000001', 'Unit One', 'skatt'),
    ('447000002', 'Unit Two', ''),
    ('447000003', 'Unit Three', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT * FROM pg_temp.lu('447000001');
SELECT * FROM pg_temp.lu('447000002');

\echo "447.2 a file without a data source column, the job's data source brreg: every row gets brreg,"
\echo "      new and existing units alike; the stored skatt of 447000001 is replaced from 2026-01-01"
SELECT pg_temp.new_job('import_447_job_only', '2026-01-01', ARRAY['tax_ident', 'name'], 'brreg');
INSERT INTO public.import_447_job_only_upload (tax_ident, name) VALUES
    ('447000001', 'Unit One'),
    ('447000004', 'Unit Four');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_447_job_only';
SELECT d.tax_ident_raw, d.data_source_code_raw, ds.code AS data_source
  FROM public.import_447_job_only_data AS d LEFT JOIN public.data_source AS ds ON ds.id = d.data_source_id
 ORDER BY d.tax_ident_raw;
SELECT * FROM pg_temp.lu('447000001');
SELECT * FROM pg_temp.lu('447000004');

\echo "447.3 a file with a data source column and the job's data source brreg: the file's value wins,"
\echo "      an empty cell takes brreg"
SELECT pg_temp.new_job('import_447_both', '2026-06-01', ARRAY['tax_ident', 'name', 'data_source_code'], 'brreg');
INSERT INTO public.import_447_both_upload (tax_ident, name, data_source_code) VALUES
    ('447000002', 'Unit Two', 'nav'),
    ('447000003', 'Unit Three', '');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_447_both';
SELECT d.tax_ident_raw, d.data_source_code_raw, ds.code AS data_source
  FROM public.import_447_both_data AS d LEFT JOIN public.data_source AS ds ON ds.id = d.data_source_id
 ORDER BY d.tax_ident_raw;
SELECT * FROM pg_temp.lu('447000002');
SELECT * FROM pg_temp.lu('447000003');

\echo "447.4 a job without a data source chosen and a file without the column: stored data sources stay"
SELECT pg_temp.new_job('import_447_none', '2026-09-01', ARRAY['tax_ident', 'name'], NULL);
INSERT INTO public.import_447_none_upload (tax_ident, name) VALUES ('447000002', 'Unit Two renamed');
CALL worker.process_tasks(p_queue => 'import');
SELECT * FROM pg_temp.lu('447000002');

ROLLBACK;
