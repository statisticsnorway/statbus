BEGIN;

\i test/setup.sql

-- 5vxfjm: an import job writes its unit rows as the job user's role (admin.import_job_process),
-- so edit_by_user_id on every row it writes is the user who made the job, here a regular user,
-- while the worker that runs the job is postgres.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- Each row an import writes to a unit table records who wrote it: the acting role and auth.uid(),
-- the value a column DEFAULT auth.uid() would stamp. Created in this transaction, rolled back.
RESET ROLE;
CREATE TABLE public.test_440_writer (table_name text, writer name, uid integer, edit_by_user_id integer);
GRANT INSERT ON public.test_440_writer TO authenticated;
CREATE FUNCTION public.test_440_record_writer() RETURNS trigger LANGUAGE plpgsql AS $test_440_record_writer$
BEGIN
    INSERT INTO public.test_440_writer VALUES (TG_TABLE_NAME, current_user, auth.uid(), NEW.edit_by_user_id);
    RETURN NEW;
END;
$test_440_record_writer$;
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.enterprise FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.legal_unit FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.establishment FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.external_ident FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.location FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.activity FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();
CREATE TRIGGER test_440_writer AFTER INSERT OR UPDATE ON public.stat_for_unit FOR EACH ROW EXECUTE FUNCTION public.test_440_record_writer();

CALL test.set_user_from_email('test.regular@statbus.org');

INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_440_lu', '2024-01-01', 'infinity', 'Test 440 (5vxfjm)', 'never'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
INSERT INTO public.import_440_lu_upload (tax_ident, name, birth_date, physical_region_code, physical_country_iso_2, primary_activity_category_code, sector_code, legal_form_code, status_code, data_source_code, employees)
SELECT t, 'LU ' || t, '2000-01-01', '0301', 'NO', '01.110', '1110', 'AS', 'active', 'brreg', '3'
  FROM unnest(ARRAY['440100001', '440100002']) AS t;

INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review)
SELECT id, 'import_440_es', '2024-01-01', 'infinity', 'Test 440 (5vxfjm)', 'never'
  FROM public.import_definition WHERE slug = 'establishment_for_lu_job_provided';
INSERT INTO public.import_440_es_upload (tax_ident, legal_unit_tax_ident, name, birth_date, physical_region_code, physical_country_iso_2, primary_activity_category_code, status_code, data_source_code, employees)
SELECT t, '440100001', 'ES ' || t, '2001-01-01', '0301', 'NO', '01.110', 'active', 'brreg', '2'
  FROM unnest(ARRAY['440200001', '440200002']) AS t;

\echo "The jobs belong to the regular user who made them:"
SELECT ij.slug, u.email, u.statbus_role
  FROM public.import_job AS ij JOIN auth.user AS u ON u.id = ij.user_id
 WHERE ij.slug LIKE 'import_440_%' ORDER BY ij.slug;

-- The worker runs the jobs as postgres, not as the user.
RESET ROLE;
\o /dev/null
CALL worker.process_tasks(p_queue => 'import');
\o
SELECT slug, state, error_count, imported_rows FROM public.import_job WHERE slug LIKE 'import_440_%' ORDER BY slug;

\echo "Every unit row the jobs wrote carries the regular user as edit_by_user_id:"
SELECT t AS table_name, u.email AS edit_by, count(*) AS rows
  FROM (
    SELECT 'enterprise' AS t, edit_by_user_id FROM public.enterprise
    UNION ALL SELECT 'legal_unit', edit_by_user_id FROM public.legal_unit
    UNION ALL SELECT 'establishment', edit_by_user_id FROM public.establishment
    UNION ALL SELECT 'external_ident', edit_by_user_id FROM public.external_ident
    UNION ALL SELECT 'location', edit_by_user_id FROM public.location
    UNION ALL SELECT 'activity', edit_by_user_id FROM public.activity
    UNION ALL SELECT 'stat_for_unit', edit_by_user_id FROM public.stat_for_unit
  ) AS s
  LEFT JOIN auth.user AS u ON u.id = s.edit_by_user_id
 GROUP BY t, u.email
 ORDER BY t, u.email;

\echo "Every unit row was written by the regular user's role, where auth.uid() is that user:"
SELECT w.table_name, w.writer, uid_user.email AS auth_uid, stamp_user.email AS edit_by, count(*) AS rows
  FROM public.test_440_writer AS w
  LEFT JOIN auth.user AS uid_user ON uid_user.id = w.uid
  LEFT JOIN auth.user AS stamp_user ON stamp_user.id = w.edit_by_user_id
 GROUP BY w.table_name, w.writer, uid_user.email, stamp_user.email
 ORDER BY w.table_name, w.writer;

\echo "The analysed data rows carry the same user:"
SELECT 'lu' AS job, u.email, count(*) FROM public.import_440_lu_data AS dt LEFT JOIN auth.user AS u ON u.id = dt.edit_by_user_id GROUP BY u.email
UNION ALL
SELECT 'es', u.email, count(*) FROM public.import_440_es_data AS dt LEFT JOIN auth.user AS u ON u.id = dt.edit_by_user_id GROUP BY u.email
ORDER BY 1, 2;

\echo "After the job the worker is postgres again:"
SELECT current_user;

ROLLBACK;
