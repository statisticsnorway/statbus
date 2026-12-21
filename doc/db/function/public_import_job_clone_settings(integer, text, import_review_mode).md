```sql
CREATE OR REPLACE FUNCTION public.import_job_clone_settings(p_source_job_id integer, p_slug text DEFAULT NULL::text, p_review import_review_mode DEFAULT NULL::import_review_mode)
 RETURNS import_job
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_source_job public.import_job;
    v_new_job public.import_job;
BEGIN
    SELECT * INTO v_source_job FROM public.import_job WHERE id = p_source_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Source import job with ID % not found.', p_source_job_id;
    END IF;

    -- The settings of the source, as a new job: admin.import_job_derive (BEFORE INSERT) gives it a
    -- slug when none is given, its tables, the definition snapshot, the current user and its expiry.
    -- A job dated by its time frame takes the frame again, so its dates follow the frame as it is now.
    INSERT INTO public.import_job (
        slug, description, note, time_frame_ident, default_valid_from, default_valid_to,
        default_data_source_code, analysis_batch_size, processing_batch_size, review,
        edit_comment, definition_id, empty_cells, strategy, date_format, derived_from_job_id
    ) VALUES (
        p_slug,
        'Clone of job #' || v_source_job.id || ': ' || COALESCE(v_source_job.description, ''),
        v_source_job.note,
        v_source_job.time_frame_ident,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_from END,
        CASE WHEN v_source_job.time_frame_ident IS NOT NULL THEN NULL ELSE v_source_job.default_valid_to END,
        -- The data source only while it is in use here: a job's data source fills every row whose
        -- file gives none, so a disabled one would be warned about on every row.
        (SELECT ds.code FROM public.data_source_enabled AS ds WHERE ds.code = v_source_job.default_data_source_code),
        v_source_job.analysis_batch_size,
        v_source_job.processing_batch_size,
        COALESCE(p_review, v_source_job.review),
        v_source_job.edit_comment,
        v_source_job.definition_id,
        v_source_job.empty_cells,
        v_source_job.strategy,
        v_source_job.date_format,
        v_source_job.id
    ) RETURNING * INTO v_new_job;
    RETURN v_new_job;
END;
$function$
```
