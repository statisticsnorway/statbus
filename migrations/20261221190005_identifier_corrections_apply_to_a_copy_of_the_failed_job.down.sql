BEGIN;

DROP FUNCTION public.corrections_applied_job(public.import_job);
DROP FUNCTION public.import_job_apply_identifier_corrections(integer, integer);
DROP FUNCTION public.import_job_identifier_error_rows(integer);
DROP FUNCTION public.import_job_clone_settings_and_upload(integer, text, public.import_review_mode, integer[]);

CREATE OR REPLACE FUNCTION public.import_job_clone_settings_and_upload(p_source_job_id integer, p_slug text DEFAULT NULL::text, p_review import_review_mode DEFAULT NULL::import_review_mode)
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

    v_new_job := public.import_job_clone_settings(p_source_job_id, p_slug, p_review);

    -- The clone states the source's file columns before its rows (admin.import_job_state_file_columns),
    -- so it reads the file the source read. The definition may have changed since (for example a
    -- statistical variable disabled): the clone's column list says what it now does with each.
    PERFORM admin.import_job_state_file_columns(p_job_id => v_new_job.id, p_column_names => v_source_columns);
    SELECT string_agg(format('%I', col), ', ') INTO v_column_list FROM unnest(v_source_columns) AS col;
    -- In the source's line order, so the clone numbers its rows as the source did. The upload table's
    -- trigger then marks the upload complete, which queues the job.
    EXECUTE format('INSERT INTO public.%I (%s) SELECT %s FROM public.%I ORDER BY row_id',
                   v_new_job.upload_table_name, v_column_list, v_column_list, v_source_job.upload_table_name);
    SELECT * INTO v_new_job FROM public.import_job WHERE id = v_new_job.id;
    RETURN v_new_job;
END;
$function$
;

COMMENT ON FUNCTION public.import_job_clone_settings_and_upload(integer, text, public.import_review_mode) IS
'A new import job with the source''s settings (public.import_job_clone_settings), its file columns and every uploaded row in the source''s line order, so it runs the same data again. The source''s upload table holds the file as uploaded until the job is deleted or expires. The command palette''s "Clone settings and upload…" calls it.';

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
        edit_comment, definition_id, empty_cells, strategy, date_format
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
        v_source_job.date_format
    ) RETURNING * INTO v_new_job;
    RETURN v_new_job;
END;
$function$
;

DROP INDEX public.import_job_derived_from_job_id_idx;
ALTER TABLE public.import_job DROP COLUMN derived_from_job_id;

END;
