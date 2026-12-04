BEGIN;

\i test/setup.sql

-- dbmsxy checks 5-6: a job runs only the import steps its file uses, and records which run and why
-- (public.import_job_step). A step that every row needs (import_step.runs = 'always') runs with its
-- own reason; a step that only attaches values the file gives runs when a used file column fills one
-- of its data columns, and is skipped otherwise. Erik's file of tax_ident, latitude and longitude runs
-- the physical location step and skips postal location, activities, contact, statistical variables
-- and tags, and still sets the coordinates. A clone states the same columns, so records the same steps.
-- A new unit from an insert-capable file without location or activity columns stores what it did
-- before steps were chosen by the file: the unit, no location, no activity.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A job on a job-provided definition, valid from p_from, stating its file's columns.
CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_from date, p_columns text[], p_comment text)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
    SELECT id, p_slug, p_from, 'infinity', p_comment, 'never'
      FROM public.import_definition WHERE slug = p_definition;
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug), p_column_names => p_columns);
$$;

-- The steps a job records, in the order they run.
CREATE FUNCTION pg_temp.steps(p_slug text)
RETURNS TABLE (step text, runs boolean, reason text)
LANGUAGE sql AS $$
    SELECT s.code, js.runs, js.reason
      FROM public.import_job_step AS js
      JOIN public.import_job AS j ON j.id = js.job_id
      JOIN public.import_step AS s ON s.id = js.step_id
     WHERE j.slug = p_slug
     ORDER BY s.priority, s.code;
$$;

-- Each establishment's units, locations and activities, by tax_ident.
CREATE FUNCTION pg_temp.establishments(p_prefix text)
RETURNS TABLE (tax_ident text, name text, valid_from date, physical_locations bigint, latitude numeric,
               longitude numeric, activities bigint)
LANGUAGE sql AS $$
    SELECT ei.ident, es.name, es.valid_from,
           (SELECT count(*) FROM public.location AS l WHERE l.establishment_id = es.id AND l.type = 'physical'),
           (SELECT l.latitude FROM public.location AS l WHERE l.establishment_id = es.id AND l.type = 'physical' ORDER BY l.valid_from DESC LIMIT 1),
           (SELECT l.longitude FROM public.location AS l WHERE l.establishment_id = es.id AND l.type = 'physical' ORDER BY l.valid_from DESC LIMIT 1),
           (SELECT count(*) FROM public.activity AS a WHERE a.establishment_id = es.id)
      FROM public.establishment AS es
      JOIN public.external_ident AS ei ON ei.establishment_id = es.id
      JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
     WHERE ei.ident LIKE p_prefix || '%'
     ORDER BY ei.ident, es.valid_from;
$$;

-- A legal unit, and an establishment of it from a file without location or activity columns.
SELECT pg_temp.new_job('import_442_lu', 'legal_unit_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'name'], 'Test 442 base');
INSERT INTO public.import_442_lu_upload (tax_ident, name) VALUES ('442000001', 'Legal unit 442');
CALL worker.process_tasks(p_queue => 'import');

SELECT pg_temp.new_job('import_442_es', 'establishment_for_lu_job_provided', '2024-01-01',
       ARRAY['tax_ident', 'legal_unit_tax_ident', 'name'], 'Test 442 base');
INSERT INTO public.import_442_es_upload (tax_ident, legal_unit_tax_ident, name) VALUES
    ('442000101', '442000001', 'Erdvig');

\echo "442.1 an insert-capable file of identifier, link and name runs the steps every row needs and skips locations, activities, contact, statistical variables and tags"
SELECT * FROM pg_temp.steps('import_442_es');

CALL worker.process_tasks(p_queue => 'import');

\echo "442.2 its new establishment is stored as before: the unit, no location, no activity"
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_442_es';
SELECT * FROM pg_temp.establishments('4420001');

-- Erik's file: tax_ident, latitude and longitude only, on an update-only definition.
-- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
RESET ROLE;
UPDATE public.import_definition SET strategy = 'update_only' WHERE slug = 'establishment_for_lu_job_provided';
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.new_job('import_442_coords', 'establishment_for_lu_job_provided', '2025-01-01',
       ARRAY['tax_ident', 'latitude', 'longitude'], 'Test 442 coordinates');

\echo "442.3 the 3-column file runs the physical location step, naming its columns, and skips the steps whose columns it lacks"
SELECT * FROM pg_temp.steps('import_442_coords');

INSERT INTO public.import_442_coords_upload (tax_ident, latitude, longitude) VALUES
    ('442000101', '58.123456', '8.234567');
CALL worker.process_tasks(p_queue => 'import');

\echo "442.4 the job finishes; the unit has no physical location, so its coordinates add one in the domestic country"
-- A new location with no region or country takes the domestic country (tgy816, owner 2026-12-04; test 465 covers the rule).
SELECT state, error IS NOT NULL AS has_job_error, imported_rows FROM public.import_job WHERE slug = 'import_442_coords';
SELECT row_id, tax_ident_raw, state, action, errors FROM public.import_442_coords_data ORDER BY row_id;
SELECT * FROM pg_temp.establishments('4420001');

\echo "442.5 a clone of the job records the same steps"
SELECT (public.import_job_clone_settings_and_upload((SELECT id FROM public.import_job WHERE slug = 'import_442_coords'), 'import_442_clone')).slug;
SELECT * FROM pg_temp.steps('import_442_clone')
EXCEPT
SELECT * FROM pg_temp.steps('import_442_coords');
SELECT count(*) AS clone_steps FROM pg_temp.steps('import_442_clone');

ROLLBACK;
