BEGIN;

\i test/setup.sql

-- dbmsxy rule 3: what a file must carry is declared per import step (import_data_column.file_requires)
-- and checked on its header (public.import_job_accept_upload_columns) when the job states it, before any row is
-- read, from the definition's strategy. Every file names its unit: at least one column of the
-- identifier step. A file whose strategy may create units (insert_only, insert_or_update) also
-- carries what a new unit cannot get any other way: its name, and, for an establishment of a legal
-- unit, the legal unit it belongs to. Status is derived and dates come from the job, so neither is
-- required. The refusal names the missing roles, their columns and the way out.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A second regular identifier type and a hierarchical one, enabled: their columns join the
-- identifier step, so either names the unit as well as tax_ident does.
UPDATE public.external_ident_type SET enabled = true WHERE code = 'stat_ident';
INSERT INTO public.external_ident_type (code, name, shape, labels, description, priority, enabled)
VALUES ('area_ident', 'Area identifier', 'hierarchical', 'region.seq', 'Region and sequence (test 436)', 50, true);

\echo "436.1 what each step requires of a file, declared on its columns"
SELECT s.code AS step, dc.column_name, dc.file_requires
  FROM public.import_data_column AS dc
  JOIN public.import_step AS s ON s.id = dc.step_id
 WHERE dc.file_requires <> 'nothing'
 ORDER BY s.priority, s.code, dc.priority, dc.column_name;

CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text) RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
    SELECT id, p_slug,
           CASE WHEN valid_time_from = 'job_provided' THEN '2025-01-01'::date END,
           CASE WHEN valid_time_from = 'job_provided' THEN 'infinity'::date END,
           'Test 436', 'never'
      FROM public.import_definition WHERE slug = p_definition;
$$;
-- States a header and shows whether the job takes it, or the refusal.
CREATE FUNCTION pg_temp.state_header(p_slug text, p_columns text[]) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
    RETURN 'taken';
EXCEPTION WHEN check_violation THEN
    RETURN SQLERRM;
END $$;
-- The refusal's hint (the way out) separately, to read it.
CREATE FUNCTION pg_temp.state_header_hint(p_slug text, p_columns text[]) RETURNS text LANGUAGE plpgsql AS $$
DECLARE v_hint text;
BEGIN
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
    RETURN 'taken';
EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_hint = PG_EXCEPTION_HINT;
    RETURN v_hint;
END $$;

-- An update-only legal unit definition: a file that only changes units it names.
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
UPDATE public.import_definition SET strategy = 'update_only' WHERE slug = 'legal_unit_source_dates';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.new_job('import_436_lu_update', 'legal_unit_source_dates');
SELECT pg_temp.new_job('import_436_lu_insert', 'legal_unit_job_provided');
SELECT pg_temp.new_job('import_436_es_insert', 'establishment_for_lu_job_provided');
SELECT pg_temp.new_job('import_436_es_informal', 'establishment_without_lu_job_provided');

\echo "436.2 an update-only file with one identifier column and one value is taken"
SELECT pg_temp.state_header('import_436_lu_update', ARRAY['valid_from', 'valid_to', 'tax_ident', 'employees']);

\echo "436.3 an update-only file without any identifier column is refused, naming the identifier columns"
SELECT pg_temp.state_header('import_436_lu_update', ARRAY['valid_from', 'valid_to', 'employees']);

\echo "436.4 an insert-capable legal unit file without a name is refused, naming the role and the way out"
SELECT pg_temp.state_header('import_436_lu_insert', ARRAY['tax_ident', 'employees']);
SELECT pg_temp.state_header_hint('import_436_lu_insert', ARRAY['tax_ident', 'employees']);

\echo "436.5 with the name it is taken"
SELECT pg_temp.state_header('import_436_lu_insert', ARRAY['tax_ident', 'name', 'employees']);

\echo "436.6 any identifier type names the unit: stat_ident, or the hierarchical area_ident"
SELECT pg_temp.state_header('import_436_lu_insert', ARRAY['stat_ident', 'name']);
SELECT pg_temp.state_header('import_436_lu_insert', ARRAY['area_ident_region', 'area_ident_seq', 'name']);

\echo "436.7 an insert-capable file for establishments of a legal unit needs the legal unit as well"
SELECT pg_temp.state_header('import_436_es_insert', ARRAY['tax_ident', 'name']);
SELECT pg_temp.state_header('import_436_es_insert', ARRAY['tax_ident', 'name', 'legal_unit_stat_ident']);

\echo "436.8 an establishment without a legal unit has no link to carry: identifier and name suffice"
SELECT pg_temp.state_header('import_436_es_informal', ARRAY['tax_ident', 'name']);

\echo "436.9 missing roles are named together: no identifier, no name, no legal unit"
SELECT pg_temp.state_header('import_436_es_insert', ARRAY['employees']);

ROLLBACK;
