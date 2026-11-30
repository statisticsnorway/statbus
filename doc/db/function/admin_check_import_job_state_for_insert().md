```sql
CREATE OR REPLACE FUNCTION admin.check_import_job_state_for_insert()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    job_state public.import_job_state;
    job_slug text;
    job_id integer;
    job_has_columns boolean;
BEGIN
    -- Extract job_slug from trigger name (format: tablename_check_state_before_insert)
    -- Using job_slug instead of job_id ensures trigger names are stable across test runs
    -- since slugs are deterministic while job_ids may vary between test runs
    job_slug := TG_ARGV[0]::text;

    SELECT j.id, j.state, EXISTS (SELECT 1 FROM public.import_job_column AS jc WHERE jc.job_id = j.id)
      INTO job_id, job_state, job_has_columns
    FROM public.import_job AS j
    WHERE j.slug = job_slug;

    IF job_state != 'waiting_for_upload' THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) is not in waiting_for_upload state', job_id, job_slug;
    END IF;

    -- The file's columns are stated before its rows (public.import_job_column), so the job knows
    -- what it does with each before any row is read.
    IF NOT job_has_columns THEN
        RAISE EXCEPTION 'Cannot insert data: import job % (slug: %) has not stated the columns its file carries', job_id, job_slug
            USING HINT = format($$State them before the rows: SELECT public.import_job_accept_upload_columns((SELECT id FROM public.import_job WHERE slug = %L), ARRAY['tax_ident', 'name']); (the header of the file)$$, job_slug);
    END IF;

    RETURN NULL; -- For BEFORE triggers with FOR EACH STATEMENT
END;
$function$
```
