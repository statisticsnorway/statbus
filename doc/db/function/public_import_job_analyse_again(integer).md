```sql
CREATE OR REPLACE FUNCTION public.import_job_analyse_again(job_id integer)
 RETURNS import_job
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_role text := current_setting('role', true);
    v_snapshot jsonb;
    v_columns text[];
    v_column_list text;
    v_saved_rows text := format('import_job_analyse_again_%s', job_id);
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = job_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % does not exist.', job_id USING ERRCODE = 'no_data_found';
    END IF;
    -- Who may analyse a job again is who may change it, as for admin.import_job_state_file_columns:
    -- the job's user or an admin; a superuser session without a role (a script or migration) any.
    IF NOT (
        (v_role = 'none' AND (SELECT rolsuper FROM pg_roles WHERE rolname = session_user))
        OR (v_role <> 'none' AND pg_has_role(v_role::name, 'admin_user', 'MEMBER'))
        OR v_job.user_id = (SELECT u.id FROM auth.user AS u WHERE u.email = v_role)
    ) THEN
        RAISE EXCEPTION 'Only the user who made import job % or an admin can analyse it again.', job_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    -- After analysis and before any approval: a job in review, or one whose analysis failed (a
    -- failure while processing has processing_start_at). Once approved, rejected, processed or
    -- cancelled, the job's result stands; a duplicate of the job analyses its rows anew.
    IF NOT (v_job.state = 'waiting_for_review'
            OR (v_job.state = 'failed' AND v_job.processing_start_at IS NULL AND v_job.changes_approved_at IS NULL)) THEN
        RAISE EXCEPTION 'Import job % (%) is %: only a job waiting for review, or whose analysis failed, can be analysed again.',
                job_id, v_job.slug, CASE v_job.state WHEN 'stopped' THEN 'cancelled' ELSE v_job.state::text END
            USING ERRCODE = 'check_violation',
                  HINT = 'To analyse its rows anew, duplicate the job with its rows (public.import_job_clone_settings_and_upload).';
    END IF;
    -- The definition as it is now, refused as a new job refuses it (admin.import_job_derive).
    SELECT * INTO v_definition FROM public.import_definition AS d WHERE d.id = v_job.definition_id;
    IF NOT FOUND OR NOT v_definition.valid THEN
        RAISE EXCEPTION 'Cannot create import job: Import definition % (%) is not valid. Error: %',
            v_job.definition_id, COALESCE(v_definition.name, 'N/A'), COALESCE(v_definition.validation_error, 'Definition not found or not marked valid');
    END IF;
    v_snapshot := import.job_definition_snapshot(v_job.definition_id);
    IF v_job.time_frame_ident IS NOT NULL THEN
        SELECT v_snapshot || jsonb_build_object('time_frame', row_to_json(tf))
          INTO v_snapshot
          FROM public.time_frame AS tf WHERE tf.ident = v_job.time_frame_ident;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Cannot create import job: time frame % does not exist (public.time_frame).', v_job.time_frame_ident;
        END IF;
    END IF;

    SELECT array_agg(jc.column_name ORDER BY jc.ordinal) INTO v_columns
      FROM public.import_job_column AS jc WHERE jc.job_id = v_job.id;
    SELECT string_agg(format('%I', col), ', ') INTO v_column_list FROM unnest(v_columns) AS col;

    -- The file's rows, in its line order, kept while the job's tables are made again.
    EXECUTE format('CREATE TEMP TABLE %I ON COMMIT DROP AS SELECT %s FROM public.%I ORDER BY row_id',
                   v_saved_rows, v_column_list, v_job.upload_table_name);

    -- Back to the job as it was made: nothing of the earlier analysis stays (no history, owner
    -- 2026-12-20). The settings are the job's; what it takes from its definition is taken again.
    EXECUTE format('DROP TABLE public.%I CASCADE', v_job.upload_table_name);
    EXECUTE format('DROP TABLE public.%I CASCADE', v_job.data_table_name);
    UPDATE public.import_job AS j
       SET definition_snapshot = v_snapshot,
           max_analysis_priority = (SELECT MAX((s->>'priority')::int)
                                      FROM jsonb_array_elements(v_snapshot->'import_step_list') AS s
                                     WHERE s->>'analyse_procedure' IS NOT NULL),
           default_valid_from = COALESCE((SELECT tf.valid_from FROM public.time_frame AS tf WHERE tf.ident = j.time_frame_ident), j.default_valid_from),
           default_valid_to = COALESCE((SELECT tf.valid_to FROM public.time_frame AS tf WHERE tf.ident = j.time_frame_ident), j.default_valid_to),
           state = 'waiting_for_upload',
           priority = NULL,
           error = NULL,
           warning = NULL,
           preparing_data_at = NULL,
           analysis_start_at = NULL,
           analysis_stop_at = NULL,
           analysis_completed_pct = 0,
           analysis_rows_per_sec = NULL,
           current_step_code = NULL,
           current_step_priority = NULL,
           total_analysis_steps_weighted = NULL,
           completed_analysis_steps_weighted = 0,
           total_rows = NULL,
           error_count = 0,
           warning_count = 0,
           empty_cells_cleared_count = NULL,
           last_progress_update = NULL
     WHERE j.id = v_job.id
    RETURNING * INTO v_job;
    PERFORM admin.import_job_generate(v_job);
    NOTIFY pgrst, 'reload schema';

    -- As a duplicate of the job does (public.import_job_clone_settings_and_upload): the file's columns
    -- are stated again, read against the definition as it is now, then its rows arrive. The upload
    -- table's trigger marks the upload complete, which queues the job.
    PERFORM admin.import_job_state_file_columns(p_job_id => v_job.id, p_column_names => v_columns);
    EXECUTE format('INSERT INTO public.%I (%s) SELECT %s FROM %I',
                   v_job.upload_table_name, v_column_list, v_column_list, v_saved_rows);
    EXECUTE format('DROP TABLE %I', v_saved_rows);

    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = job_id;
    RETURN v_job;
END;
$function$
```
