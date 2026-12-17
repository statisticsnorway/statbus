BEGIN;

\i test/setup.sql

-- vtz970: a job reads all its dates in one stated format (public.import_job.date_format, see the
-- type public.import_date_format), YYYY-MM-DD unless the job or its definition states another.
-- Any date cell that does not parse in that format, wrong form or not a real day, fails the whole
-- job before analysis: each bad cell gets a row error naming the value and the format, the job is
-- failed with one message, and no unit is written.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_date_format public.import_date_format)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment, review, date_format)
    SELECT id, p_slug, '2024-01-01', 'infinity', 'Test 470 ' || p_slug, 'never', p_date_format
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    PERFORM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => ARRAY['tax_ident', 'name', 'birth_date', 'sector_code']);
END $$;

CREATE FUNCTION pg_temp.birth_dates(p_prefix text)
RETURNS TABLE (tax_ident text, birth_date date)
LANGUAGE sql AS $$
    SELECT ei.ident, lu.birth_date
      FROM public.legal_unit AS lu
      JOIN public.external_ident AS ei ON ei.legal_unit_id = lu.id
     WHERE ei.ident LIKE p_prefix || '%'
     ORDER BY ei.ident;
$$;

\echo "470.1 a definition's default format reaches a new job; YYYY-MM-DD by default"
SELECT d.slug, d.date_format AS definition_default FROM public.import_definition AS d WHERE d.slug = 'legal_unit_job_provided';
INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, edit_comment)
SELECT id, 'import_470_default', '2024-01-01', 'infinity', 'Test 470 default'
  FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
SELECT slug, date_format FROM public.import_job WHERE slug = 'import_470_default';

\echo "470.2 an ISO job imports its dates unchanged"
SELECT pg_temp.new_job('import_470_iso', 'YYYY-MM-DD');
INSERT INTO public.import_470_iso_upload (tax_ident, name, birth_date, sector_code) VALUES
    ('470000001', 'Iso one', '2010-08-17', '1110'),
    ('470000002', 'Iso two', '1999-02-01', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error, error_count FROM public.import_job WHERE slug = 'import_470_iso';
SELECT * FROM pg_temp.birth_dates('47000000');

\echo "470.3 one 17/08/2010 in a YYYY-MM-DD job fails the whole job; no unit is written; the row names the value and the format"
SELECT pg_temp.new_job('import_470_bad', 'YYYY-MM-DD');
INSERT INTO public.import_470_bad_upload (tax_ident, name, birth_date, sector_code) VALUES
    ('470000101', 'Good one', '2010-08-17', '1110'),
    ('470000102', 'Bad one', '17/08/2010', '1110'),
    ('470000103', 'Good two', '2011-01-01', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error, error_count FROM public.import_job WHERE slug = 'import_470_bad';
SELECT row_id, birth_date_raw, state, errors FROM public.import_470_bad_data ORDER BY row_id;
SELECT * FROM pg_temp.birth_dates('4700001');

\echo "470.4 a DD/MM/YYYY job stores 01/02/1999 as 1999-02-01"
SELECT pg_temp.new_job('import_470_dmy', 'DD/MM/YYYY');
INSERT INTO public.import_470_dmy_upload (tax_ident, name, birth_date, sector_code) VALUES
    ('470000201', 'Day first', '01/02/1999', '1110'),
    ('470000202', 'Day first too', '17/08/2010', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error, error_count FROM public.import_job WHERE slug = 'import_470_dmy';
SELECT * FROM pg_temp.birth_dates('4700002');

\echo "470.5 2010-02-31 is not a real day and fails the job"
SELECT pg_temp.new_job('import_470_nonday', 'YYYY-MM-DD');
INSERT INTO public.import_470_nonday_upload (tax_ident, name, birth_date, sector_code) VALUES
    ('470000301', 'No such day', '2010-02-31', '1110');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, error, error_count FROM public.import_job WHERE slug = 'import_470_nonday';
SELECT row_id, birth_date_raw, state, errors FROM public.import_470_nonday_data ORDER BY row_id;
SELECT * FROM pg_temp.birth_dates('4700003');

\echo "470.6 parse_date reads each format by its exact shape only"
SELECT f, v, import.parse_date(v, f::public.import_date_format) AS parsed
  FROM (VALUES ('YYYY-MM-DD', '2010-08-17'), ('YYYY-MM-DD', '20100817'), ('YYYY-MM-DD', 'Aug 17 2010'),
               ('YYYY-MM-DD', '2010-08-17x'), ('DD.MM.YYYY', '17.08.2010'), ('DD.MM.YYYY', '17/08/2010'),
               ('DD/MM/YYYY', '17/08/10'), ('MM/DD/YYYY', '08/17/2010'), ('MM/DD/YYYY', '17/08/2010')) AS t(f, v);

ROLLBACK;
