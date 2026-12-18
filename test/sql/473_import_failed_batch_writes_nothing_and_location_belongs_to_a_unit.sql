-- gwn5mm: a batch whose step fails writes nothing: the enterprises, legal units and locations of its
-- earlier steps are rolled back, and the job fails with the step's error, stored once on the job
-- (import_job.error.processing_failed; the rows keep their state, see 476). A location
-- belongs to one unit. admin.delete_unitless_locations_and_enterprises removes what failed jobs left
-- behind before, and leaves valid units alone.
\i test/setup.sql
\set ON_ERROR_STOP on

CREATE PROCEDURE test_473_new_job(p_slug text, p_prefix text) LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
  SELECT id, p_slug, '2025-01-01', 'infinity', 'Test 473 (gwn5mm)', 'never'
    FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
  PERFORM public.import_job_accept_upload_columns(
      p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
      p_column_names => ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_postcode',
                              'physical_country_iso_2', 'physical_region_code', 'email_address']);
  EXECUTE format($sql$INSERT INTO public.%1$I (tax_ident, name, physical_address_part1, physical_postcode,
                                               physical_country_iso_2, physical_region_code, email_address)
                 SELECT %2$L || g, 'Unit ' || %2$L || g, 'Storgata ' || g, '0155', 'NO', '0301', 'unit' || g || '@example.no'
                   FROM generate_series(1, 3) AS g$sql$,
                 p_slug || '_upload' /* %1$I */, p_prefix /* %2$L */);
END;
$$;

BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all
COMMIT;

\echo "473.1 a step that fails the batch (contact) leaves nothing of the batch behind"
-- The contact step fails: a trigger refuses every contact.
CREATE FUNCTION test_473_refuse_contact() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN RAISE EXCEPTION 'Test 473 refuses contacts'; END;
$$;
CREATE TRIGGER test_473_refuse_contact BEFORE INSERT ON public.contact
  FOR EACH ROW EXECUTE FUNCTION test_473_refuse_contact();
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_473_new_job('import_473_fails', '94730000');
COMMIT;
-- The job's warnings print the failure's context, which names table oids; the queries below show it.
SET client_min_messages TO error;
CALL worker.process_tasks(p_queue => 'import');
RESET client_min_messages;
-- Stored once on the job (import_job.error.processing_failed); the rows keep their state, no copy.
SELECT state, error::jsonb -> 'processing_failed' ->> 'step' AS failed_step
     , error::jsonb -> 'processing_failed' ->> 'message' AS failed_message
     , imported_rows, error_count
     , (SELECT count(*) FROM public.import_473_fails_data WHERE state = 'error') AS rows_in_error
  FROM public.import_job WHERE slug = 'import_473_fails';
SELECT row_id, state, action, errors FROM public.import_473_fails_data ORDER BY row_id;
SELECT (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.legal_unit) AS legal_units
     , (SELECT count(*) FROM public.location) AS locations
     , (SELECT count(*) FROM public.external_ident) AS external_idents;
DROP TRIGGER test_473_refuse_contact ON public.contact;

\echo "473.2 the same units import once the step works"
BEGIN;
CALL test.set_user_from_email('test.admin@statbus.org');
CALL test_473_new_job('import_473_ok', '94730000');
COMMIT;
CALL worker.process_tasks(p_queue => 'import');
SELECT state, error, imported_rows FROM public.import_job WHERE slug = 'import_473_ok';
SELECT (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.legal_unit) AS legal_units
     , (SELECT count(*) FROM public.location) AS locations
     , (SELECT count(*) FROM public.contact) AS contacts;

\echo "473.3 a location without a unit is refused"
BEGIN;
SAVEPOINT before_location;
\set ON_ERROR_STOP off
\set VERBOSITY terse
INSERT INTO public.location (type, address_part1, valid_from, valid_until, edit_by_user_id)
VALUES ('physical', 'Nowhere 1', '2025-01-01', 'infinity', (SELECT id FROM auth.user WHERE email = 'test.admin@statbus.org'));
\set VERBOSITY default
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT before_location;
ROLLBACK;

\echo "473.4 the repair removes locations and enterprises a failed job left, and keeps the valid units"
BEGIN;
-- Seed what a failed batch left before the rollback: a location without a unit (the CHECK is lifted for
-- the seed, as before the migration) and an enterprise without a unit.
ALTER TABLE public.location DROP CONSTRAINT "location belongs to one unit";
INSERT INTO public.location (type, address_part1, valid_from, valid_until, edit_by_user_id)
VALUES ('physical', 'Orphan 1', '2025-01-01', 'infinity', (SELECT id FROM auth.user WHERE email = 'test.admin@statbus.org'))
     , ('postal', 'Orphan 2', '2025-01-01', 'infinity', (SELECT id FROM auth.user WHERE email = 'test.admin@statbus.org'));
INSERT INTO public.enterprise (edit_by_user_id, edit_comment)
SELECT id, 'Test 473 orphan' FROM auth.user WHERE email = 'test.admin@statbus.org';
SELECT (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.location) AS locations
     , (SELECT count(*) FROM public.location WHERE legal_unit_id IS NULL AND establishment_id IS NULL) AS unitless_locations;
CALL admin.delete_unitless_locations_and_enterprises();
ALTER TABLE public.location
    ADD CONSTRAINT "location belongs to one unit" CHECK (num_nonnulls(establishment_id, legal_unit_id) = 1);
SELECT lu.name, l.type, l.address_part1, en.edit_comment AS enterprise_comment
  FROM public.legal_unit AS lu
  JOIN public.enterprise AS en ON en.id = lu.enterprise_id
  JOIN public.location AS l ON l.legal_unit_id = lu.id
 ORDER BY lu.name;
SELECT (SELECT count(*) FROM public.enterprise) AS enterprises
     , (SELECT count(*) FROM public.location) AS locations
     , (SELECT count(*) FROM public.contact) AS contacts;
COMMIT;
