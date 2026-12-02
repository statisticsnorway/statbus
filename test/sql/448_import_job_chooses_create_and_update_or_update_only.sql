BEGIN;

\i test/setup.sql

-- dbmsxy (owner 2026-12-02 13:44): which units a job may touch is the job's own choice, made under
-- Advanced on the upload page before the file is sent: Create and update (insert_or_update) or Update only
-- (update_only). One definition serves both; a job states its strategy, or takes its definition's
-- (admin.import_job_derive). Update only changes units that exist and needs only their identifier.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A job of the legal unit definition, with the strategy given (NULL takes the definition's).
CREATE FUNCTION pg_temp.new_job(p_slug text, p_from date, p_strategy text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, strategy)
    SELECT id, p_slug, p_from, 'infinity', 'Test 448 ' || p_slug, 'never', p_strategy::public.import_strategy
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
END $$;

CREATE FUNCTION pg_temp.lu(p_tax_ident text)
RETURNS TABLE (valid_from date, name text, sector text)
LANGUAGE sql AS $$
    SELECT lu.valid_from, lu.name, s.code
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id AND ei.ident = p_tax_ident
      LEFT JOIN public.sector AS s ON s.id = lu.sector_id
     WHERE lu.valid_until > '2025-01-01'
     ORDER BY lu.valid_from;
$$;

\echo "448.1 a job states no strategy: it takes its definition's (insert_or_update)"
SELECT pg_temp.new_job('import_448_base', '2025-01-01', NULL);
SELECT slug, strategy FROM public.import_job WHERE slug = 'import_448_base';
SELECT column_name, use FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_448_base'),
    p_column_names => ARRAY['tax_ident', 'name', 'sector_code']);
INSERT INTO public.import_448_base_upload (tax_ident, name, sector_code) VALUES ('448000001', 'Unit One', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT * FROM pg_temp.lu('448000001');

\echo "448.2 the same definition, the job chooses Update only: a file of identifier and sector, no name,"
\echo "      is accepted; the existing unit's sector changes from 2026-01-01, its name stays; an unknown"
\echo "      unit is refused"
SELECT pg_temp.new_job('import_448_update', '2026-01-01', 'update_only');
SELECT slug, strategy FROM public.import_job WHERE slug = 'import_448_update';
SELECT column_name, use FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_448_update'),
    p_column_names => ARRAY['tax_ident', 'sector_code']);
INSERT INTO public.import_448_update_upload (tax_ident, sector_code) VALUES ('448000001', '2100'), ('448000099', '2100');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error_count FROM public.import_job WHERE slug = 'import_448_update';
SELECT tax_ident_raw, state, action, errors FROM public.import_448_update_data ORDER BY row_id;
SELECT * FROM pg_temp.lu('448000001');
SELECT count(*) AS units_448000099 FROM public.external_ident WHERE ident = '448000099';

\echo "448.3 Create and update refuses the same header: a file that may create units needs their name"
SELECT pg_temp.new_job('import_448_create', '2026-01-01', 'insert_or_update');
SAVEPOINT header;
SELECT public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_448_create'),
    p_column_names => ARRAY['tax_ident', 'sector_code']);
ROLLBACK TO SAVEPOINT header;

\echo "448.4 the choice is the job's until its file is sent: changed while it waits for its file, refused after"
UPDATE public.import_job SET strategy = 'update_only' WHERE slug = 'import_448_create';
SELECT slug, strategy, state FROM public.import_job WHERE slug = 'import_448_create';
SAVEPOINT after_upload;
UPDATE public.import_job SET strategy = 'insert_or_update' WHERE slug = 'import_448_update';
ROLLBACK TO SAVEPOINT after_upload;

ROLLBACK;
