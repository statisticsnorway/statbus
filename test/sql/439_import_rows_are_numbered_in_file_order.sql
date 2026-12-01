-- test-isolation: database-per-test
--
-- ahv2q2: an import job numbers its rows in the order of the uploaded file, so row N in the
-- review page, the download and every error message is line N of the file.
--
-- COPY into a table created in an earlier transaction may store a later line of the file in free
-- space it left on an earlier page, so the upload table's physical order is not the file's (for
-- this file, about a quarter of its lines). Production creates the upload table when the job is
-- created and COPY runs later in the upload's own transaction, so this test commits between the
-- two, as production does; a test inside one transaction would see COPY append in order. Hence
-- its own database.

\i test/setup.sql

\echo "=== Test 439: import rows are numbered in file order ==="

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all

-- The job and its upload table are committed before the upload, as when the page creates the job.
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, time_frame_ident, review, user_id)
SELECT d.id, 'import_439_lu', 'Test 439 rows numbered in file order', 'Test 439', 'live', 'never', u.id
FROM public.import_definition AS d, auth.user AS u
WHERE d.slug = 'legal_unit_job_provided' AND u.email = 'test.admin@statbus.org';

-- 3,000 legal units in the columns of a usual legal unit file, whose lines vary in length. Each
-- line's phone_number is its line number in the file. Lines 7, 2000 and 2900 share tax_ident
-- 900000007, so the job reports them as duplicates of each other.
\copy public.import_439_lu_upload(tax_ident,name,birth_date,physical_address_part1,physical_address_part2,physical_postplace,physical_region_code,physical_country_iso_2,postal_address_part3,postal_postplace,postal_country_iso_2,web_address,email_address,phone_number,landline,mobile_number,fax_number,primary_activity_category_code,secondary_activity_category_code,legal_form_code,status_code,unit_size_code,data_source_code,employees,turnover) FROM 'test/data/439_rows_numbered_in_file_order.csv' WITH (FORMAT csv, HEADER true)

CALL worker.process_tasks(p_queue => 'import');

\echo "Every row of the job is numbered by its line in the file:"
SELECT count(*) AS rows,
       count(*) FILTER (WHERE row_id = phone_number_raw::integer) AS row_id_is_file_line
FROM public.import_439_lu_data;

\echo "The upload table holds the same number, given as each line arrived:"
SELECT count(*) AS rows,
       count(*) FILTER (WHERE row_id = phone_number::integer) AS row_id_is_file_line
FROM public.import_439_lu_upload;

\echo "The duplicate identifier names the file lines that share it:"
SELECT row_id, errors->>'tax_ident_raw' AS error
FROM public.import_439_lu_data
WHERE tax_ident_raw = '900000007'
ORDER BY row_id;
