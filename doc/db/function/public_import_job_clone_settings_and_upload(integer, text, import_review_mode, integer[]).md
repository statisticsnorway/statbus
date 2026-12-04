```sql
CREATE OR REPLACE FUNCTION public.import_job_clone_settings_and_upload(p_source_job_id integer, p_slug text DEFAULT NULL::text, p_review import_review_mode DEFAULT NULL::import_review_mode, p_row_ids integer[] DEFAULT NULL::integer[])
 RETURNS import_job
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_source_job public.import_job;
    v_new_job public.import_job;
    v_source_columns text[];
    v_column_list text;
BEGIN
    SELECT * INTO v_source_job FROM public.import_job WHERE id = p_source_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Source import job with ID % not found.', p_source_job_id;
    END IF;
    IF to_regclass(format('public.%I', v_source_job.upload_table_name)) IS NULL THEN
        RAISE EXCEPTION 'Import job % (%) has no upload to clone', v_source_job.id, v_source_job.slug
            USING HINT = 'Clone its settings instead: public.import_job_clone_settings.';
    END IF;
    SELECT array_agg(jc.column_name ORDER BY jc.ordinal) INTO v_source_columns
      FROM public.import_job_column AS jc
     WHERE jc.job_id = v_source_job.id;
    IF v_source_columns IS NULL THEN
        RAISE EXCEPTION 'Import job % (%) has no stated file columns to clone', v_source_job.id, v_source_job.slug;
    END IF;
    IF p_row_ids IS NOT NULL AND cardinality(p_row_ids) = 0 THEN
        RAISE EXCEPTION 'No rows to clone from import job % (%)', v_source_job.id, v_source_job.slug;
    END IF;

    v_new_job := public.import_job_clone_settings(p_source_job_id, p_slug, p_review);

    -- The clone states the source's file columns before its rows (admin.import_job_state_file_columns),
    -- so it reads the file the source read. The definition may have changed since (for example a
    -- statistical variable disabled): the clone's column list says what it now does with each.
    PERFORM admin.import_job_state_file_columns(p_job_id => v_new_job.id, p_column_names => v_source_columns);
    SELECT string_agg(format('%I', col), ', ') INTO v_column_list FROM unnest(v_source_columns) AS col;
    -- Each row keeps its source row's number, so row 7 of the clone is row 7 of the source, also when
    -- only some rows are copied. The upload table's trigger then marks the upload complete, which
    -- queues the job; it runs once this transaction commits.
    EXECUTE format('INSERT INTO public.%1$I (row_id, %2$s) OVERRIDING SYSTEM VALUE
                    SELECT row_id, %2$s FROM public.%3$I WHERE $1 IS NULL OR row_id = ANY($1) ORDER BY row_id',
                   v_new_job.upload_table_name, v_column_list, v_source_job.upload_table_name)
      USING p_row_ids;
    SELECT * INTO v_new_job FROM public.import_job WHERE id = v_new_job.id;
    RETURN v_new_job;
END;
$function$
```
