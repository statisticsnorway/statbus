-- nzp2qd: Reject records who rejected the job under review (public.import_job.rejected_by_user_id),
-- as Cancel records who cancelled it. Any end of a review, stopping included, releases the jobs the
-- worker held behind it (admin.import_job_state_change_after), so a job queued behind a cancelled
-- review runs to the end. A rejected job reaches its final state, finished, with nothing imported.
\i test/setup.sql
\set ON_ERROR_STOP on

CREATE PROCEDURE test_471_new_job(p_slug text, p_review public.import_review_mode) LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
  SELECT id, p_slug, '2025-01-01', 'infinity', 'Test 471 (nzp2qd)', p_review
    FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
  PERFORM public.import_job_accept_upload_columns(
      p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
      p_column_names => ARRAY['tax_ident', 'name']);
  EXECUTE format($sql$INSERT INTO public.%1$I (tax_ident, name)
                 SELECT %2$L || lpad(g::text, 6, '0'), %3$L || g FROM generate_series(1, 5) AS g$sql$,
                 p_slug || '_upload' /* %1$I */, (100 + length(p_slug))::text /* %2$L */, p_slug || ' ' /* %3$L */);
END;
$$;

CREATE VIEW test_471_job AS
SELECT j.slug, j.state, j.imported_rows
     , j.changes_rejected_at IS NOT NULL AS has_rejected_at
     , (SELECT u.email FROM auth.user AS u WHERE u.id = j.stopped_by_user_id) AS stopped_by
  FROM public.import_job AS j
 WHERE j.slug LIKE 'import_471_%';

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
CALL test_471_new_job('import_471_a_review', 'always');
CALL test_471_new_job('import_471_b_queued', 'never');
COMMIT;

\echo "471.1 a job queued behind a job under review waits"
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows FROM test_471_job ORDER BY slug;

\echo "471.2 cancelling the job under review releases the queued job, which runs to the end"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT state FROM public.import_job_stop((SELECT id FROM public.import_job WHERE slug = 'import_471_a_review'));
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, stopped_by FROM test_471_job ORDER BY slug;

\echo "471.3 rejecting a job under review records who rejected it and when, and the job reaches finished"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_471_new_job('import_471_c_rejected', 'always');
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, has_rejected_at FROM test_471_job WHERE slug = 'import_471_c_rejected';
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
UPDATE public.import_job SET state = 'rejected' WHERE slug = 'import_471_c_rejected';
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT j.slug, j.state, j.imported_rows, j.has_rejected_at, j.stopped_by
     , (SELECT u.email FROM auth.user AS u WHERE u.id = ij.rejected_by_user_id) AS rejected_by
  FROM test_471_job AS j JOIN public.import_job AS ij ON ij.slug = j.slug
 WHERE j.slug = 'import_471_c_rejected';

\echo "471.4 the column says what it records"
SELECT col_description('public.import_job'::regclass,
       (SELECT attnum FROM pg_attribute WHERE attrelid = 'public.import_job'::regclass AND attname = 'rejected_by_user_id'))
       IS NOT NULL AS rejected_by_user_id_is_described;

