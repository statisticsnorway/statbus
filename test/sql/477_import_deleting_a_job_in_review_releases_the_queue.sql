-- nzp2qd: a job's end in any form releases the jobs the worker held behind it
-- (admin.import_job_release_queued). Deletion is one such end: a job deleted while
-- waiting_for_review releases the job queued behind it, which runs to the end.
\i test/setup.sql
\set ON_ERROR_STOP on

CREATE PROCEDURE test_477_new_job(p_slug text, p_review public.import_review_mode) LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
  SELECT id, p_slug, '2025-01-01', 'infinity', 'Test 477 (nzp2qd)', p_review
    FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
  PERFORM public.import_job_accept_upload_columns(
      p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
      p_column_names => ARRAY['tax_ident', 'name']);
  EXECUTE format($sql$INSERT INTO public.%1$I (tax_ident, name)
                 SELECT %2$L || lpad(g::text, 6, '0'), %3$L || g FROM generate_series(1, 5) AS g$sql$,
                 p_slug || '_upload' /* %1$I */, (100 + length(p_slug))::text /* %2$L */, p_slug || ' ' /* %3$L */);
END;
$$;

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
CALL test_477_new_job('import_477_a_review', 'always');
CALL test_477_new_job('import_477_b_queued', 'never');
COMMIT;

\echo "477.1 a job queued behind a job under review waits"
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM public.import_job WHERE slug LIKE 'import_477_%' ORDER BY slug;

\echo "477.2 deleting the job under review releases the queued job, which runs to the end"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
DELETE FROM public.import_job WHERE slug = 'import_477_a_review';
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM public.import_job WHERE slug LIKE 'import_477_%' ORDER BY slug;
