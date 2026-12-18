-- gwn5mm: processing that stops in a batch keeps the batches before it imported and undoes only its own
-- batch. The failure is stored once, on the job, as import_job.error.processing_failed: the step, the
-- batch and its rows, the rows imported before it, and what the database said. The rows get no copy,
-- keep their own state, and error_count counts only rows in error.
\i test/setup.sql
\set ON_ERROR_STOP on

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
COMMIT;

\echo "476.1 the contact step fails batch 2 of 3"
-- Test only: the contact step refuses the contacts of batch 2's rows (rows 3-4).
CREATE FUNCTION test_476_refuse_batch_2() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.email_address IN ('unit3@example.no', 'unit4@example.no') THEN
    RAISE EXCEPTION 'Test 476 refuses % (batch 2)', NEW.email_address;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER test_476_refuse_batch_2 BEFORE INSERT ON public.contact
  FOR EACH ROW EXECUTE FUNCTION test_476_refuse_batch_2();

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
-- Two rows per processing batch: six rows make three batches.
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, processing_batch_size)
SELECT id, 'import_476', '2025-01-01', 'infinity', 'Test 476 (gwn5mm)', 'never', 2
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT count(*) AS accepted_columns FROM public.import_job_accept_upload_columns(
    p_job_id => (SELECT id FROM public.import_job WHERE slug = 'import_476'),
    p_column_names => ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_postcode',
                            'physical_country_iso_2', 'physical_region_code', 'email_address']);
INSERT INTO public.import_476_upload (tax_ident, name, physical_address_part1, physical_postcode,
                                      physical_country_iso_2, physical_region_code, email_address)
SELECT '94760000' || g, 'Unit ' || g, 'Storgata ' || g, '0155', 'NO', '0301', 'unit' || g || '@example.no'
  FROM generate_series(1, 6) AS g;
COMMIT;
-- The job's warnings print the failure's context, which names table oids; the queries below show it.
SET client_min_messages TO error;
CALL worker.process_tasks(p_queue => 'import');
RESET client_min_messages;
DROP TRIGGER test_476_refuse_batch_2 ON public.contact;

\echo "The job failed in batch 2 of 3, rows 3-4, at the contact step; batch 1's 2 rows stay imported"
SELECT state, imported_rows, error_count FROM public.import_job WHERE slug = 'import_476';
SELECT f.step, f.batch_seq, f.batch_count, f.first_row_id, f.last_row_id, f.imported_rows,
       f.message, f.sqlstate, f.detail, f.context LIKE '%test_476_refuse_batch_2%' AS context_names_the_trigger
  FROM public.import_job AS j
 CROSS JOIN LATERAL jsonb_to_record(j.error::jsonb -> 'processing_failed')
       AS f(step text, batch_seq int, batch_count int, first_row_id int, last_row_id int, imported_rows int,
            message text, sqlstate text, detail text, context text)
 WHERE j.slug = 'import_476';
SELECT jsonb_object_keys(error::jsonb) AS error_keys FROM public.import_job WHERE slug = 'import_476';

\echo "The rows keep their own state and get no copy of the failure"
SELECT row_id, batch_seq, state, action, errors FROM public.import_476_data ORDER BY row_id;

\echo "Batch 1 is imported; batches 2 and 3 wrote nothing"
SELECT lu.name, c.email_address
  FROM public.legal_unit AS lu
  LEFT JOIN public.contact AS c ON c.legal_unit_id = lu.id
 ORDER BY lu.name;
SELECT (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.location) AS locations;

\i test/rollback_unless_persist_is_specified.sql
