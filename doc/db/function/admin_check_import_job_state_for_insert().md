```sql
CREATE OR REPLACE FUNCTION admin.check_import_job_state_for_insert()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    job_state public.import_job_state;
    job_slug text;
    job_id integer;
    job_upload_columns text[];
    unknown_columns text[];
BEGIN
    -- Extract job_slug from trigger name (format: tablename_check_state_before_insert)
    -- Using job_slug instead of job_id ensures trigger names are stable across test runs
    -- since slugs are deterministic while job_ids may vary between test runs
    job_slug := TG_ARGV[0]::text;

    SELECT id, state, upload_columns INTO job_id, job_state, job_upload_columns
    FROM public.import_job
    WHERE slug = job_slug;

    IF job_state != 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) is not in waiting_for_upload state', job_id, job_slug;
    END IF;

    -- The file's columns are stated before its rows (public.import_job.upload_columns).
    IF job_upload_columns IS NULL THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) has not stated the columns its file carries', job_id, job_slug
            USING HINT = format('State them before the rows: UPDATE public.import_job SET upload_columns = ARRAY[''tax_ident'', ''name''] WHERE slug = %L; (the header of the file, each a column of public.%I)', job_slug, TG_TABLE_NAME);
    END IF;

    SELECT array_agg(c ORDER BY c) INTO unknown_columns
    FROM unnest(job_upload_columns) AS c
    WHERE NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute AS a
        WHERE a.attrelid = TG_RELID AND a.attname = c AND a.attnum > 0 AND NOT a.attisdropped);
    IF unknown_columns IS NOT NULL THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) lists upload columns that public.% does not have: %', job_id, job_slug, TG_TABLE_NAME, array_to_string(unknown_columns, ', ');
    END IF;

    RETURN NULL; -- For BEFORE triggers with FOR EACH STATEMENT
END;
$function$
```
