BEGIN;

CREATE FUNCTION import.job_definition_snapshot(definition_id integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $job_definition_snapshot$
DECLARE
    v_snapshot jsonb;
BEGIN
    SELECT jsonb_build_object(
        'import_definition', (SELECT row_to_json(d) FROM public.import_definition d WHERE d.id = job_definition_snapshot.definition_id),
        'import_step_list', (SELECT jsonb_agg(row_to_json(s) ORDER BY s.priority) FROM public.import_step s JOIN public.import_definition_step ds_link ON s.id = ds_link.step_id WHERE ds_link.definition_id = job_definition_snapshot.definition_id),
        'import_data_column_list', (
            SELECT jsonb_agg(row_to_json(dc) ORDER BY s_link.priority, dc.priority, dc.column_name)
            FROM public.import_data_column dc
            JOIN public.import_step s_link ON dc.step_id = s_link.id
            JOIN public.import_definition_step ds_link ON s_link.id = ds_link.step_id
            WHERE ds_link.definition_id = job_definition_snapshot.definition_id
        ),
        'import_source_column_list', (SELECT jsonb_agg(row_to_json(sc_list) ORDER BY sc_list.priority) FROM public.import_source_column sc_list WHERE sc_list.definition_id = job_definition_snapshot.definition_id),
        'import_mapping_list', (
            SELECT jsonb_agg(
                jsonb_build_object(
                    'mapping', row_to_json(m_map),
                    'source_column', row_to_json(sc_map),
                    'target_data_column', row_to_json(dc_map)
                ) ORDER BY s_link.priority, dc_map.priority, dc_map.column_name, m_map.id
            )
            FROM public.import_mapping m_map
            LEFT JOIN public.import_source_column sc_map ON m_map.source_column_id = sc_map.id AND sc_map.definition_id = m_map.definition_id -- Ensure source_column is for the same definition
            JOIN public.import_data_column dc_map ON m_map.target_data_column_id = dc_map.id
            JOIN public.import_step s_link ON dc_map.step_id = s_link.id
            JOIN public.import_definition_step ds_map_link ON s_link.id = ds_map_link.step_id AND ds_map_link.definition_id = m_map.definition_id -- Ensure data_column's step is linked to this definition
            WHERE m_map.definition_id = job_definition_snapshot.definition_id
        )
    ) INTO v_snapshot;

    IF v_snapshot IS NULL OR NOT (
        v_snapshot ? 'import_definition' AND
        v_snapshot ? 'import_step_list' AND
        v_snapshot ? 'import_data_column_list' AND
        v_snapshot ? 'import_source_column_list' AND
        v_snapshot ? 'import_mapping_list'
    ) THEN
         RAISE EXCEPTION 'Failed to generate a complete definition snapshot for definition_id %. It is missing one or more required keys: import_definition, import_step_list, import_data_column_list, import_source_column_list, import_mapping_list.', job_definition_snapshot.definition_id;
    END IF;

    RETURN v_snapshot;
END;
$job_definition_snapshot$;

COMMENT ON FUNCTION import.job_definition_snapshot(integer) IS
'The import definition as it is now, as a job carries it in public.import_job.definition_snapshot: the definition, its steps, data columns, source columns and mappings. A new job takes it (admin.import_job_derive), and so does a job analysed again (public.import_job_analyse_again), so a fixed definition reaches its rows. The time frame of a job dated by one is the job''s, added by the caller.';

CREATE OR REPLACE FUNCTION admin.import_job_derive()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    definition public.import_definition;
    v_snapshot JSONB;
BEGIN
    SELECT * INTO definition
    FROM public.import_definition
    WHERE id = NEW.definition_id;

    -- Check if definition exists and is marked as valid
    IF NOT FOUND OR NOT definition.valid THEN
        RAISE EXCEPTION 'Cannot create import job: Import definition % (%) is not valid. Error: %',
            NEW.definition_id, COALESCE(definition.name, 'N/A'), COALESCE(definition.validation_error, 'Definition not found or not marked valid');
    END IF;

    -- Validate time_frame_ident if provided on the job
    IF NEW.time_frame_ident IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.time_frame WHERE ident = NEW.time_frame_ident) THEN
        RAISE EXCEPTION 'Cannot create import job: time frame % does not exist (public.time_frame).', NEW.time_frame_ident;
    END IF;

    IF NEW.slug IS NULL THEN
        NEW.slug := format('import_job_%s', NEW.id);
    END IF;

    NEW.upload_table_name := format('%I', NEW.slug || '_upload');
    NEW.data_table_name := format('%I', NEW.slug || '_data');

    -- The definition as it is now (import.job_definition_snapshot), as analyse again takes it too.
    v_snapshot := import.job_definition_snapshot(NEW.definition_id);

    -- Validate and set default validity dates based on the definition's declarative valid_time_from
    IF definition.valid_time_from = 'job_provided' THEN
        -- Case A: The definition requires job-level dates. The user must provide EITHER a time_frame_ident OR explicit dates, but not both.
        IF NEW.time_frame_ident IS NOT NULL AND (NEW.default_valid_from IS NOT NULL OR NEW.default_valid_to IS NOT NULL) THEN
            RAISE EXCEPTION 'Cannot specify both a time_frame_ident and explicit default_valid_from/to dates for a job with definition %.', definition.name;
        END IF;
        IF NEW.time_frame_ident IS NULL AND (NEW.default_valid_from IS NULL OR NEW.default_valid_to IS NULL) THEN
            RAISE EXCEPTION 'Must specify either a time_frame_ident or explicit default_valid_from/to dates for a job with definition %.', definition.name;
        END IF;

        -- If time_frame_ident is provided, derive the default dates.
        IF NEW.time_frame_ident IS NOT NULL THEN
            SELECT tf.valid_from, tf.valid_to
            INTO NEW.default_valid_from, NEW.default_valid_to
            FROM public.time_frame tf
            WHERE tf.ident = NEW.time_frame_ident;

            SELECT v_snapshot || jsonb_build_object('time_frame', row_to_json(tf))
            INTO v_snapshot
            FROM public.time_frame tf WHERE tf.ident = NEW.time_frame_ident;
        END IF;

    ELSIF definition.valid_time_from = 'source_columns' THEN
        IF NEW.time_frame_ident IS NOT NULL THEN
            RAISE EXCEPTION 'Cannot specify a time_frame_ident for an import job when its definition (%) has valid_time_from="source_columns".', definition.name;
        END IF;
        IF NEW.default_valid_from IS NOT NULL OR NEW.default_valid_to IS NOT NULL THEN
            RAISE EXCEPTION 'Cannot specify default_valid_from/to for an import job when its definition (%) has valid_time_from="source_columns".', definition.name;
        END IF;
    END IF;

    -- Resolve unique_units: job override > definition default
    IF NEW.unique_units IS NULL THEN
        NEW.unique_units := COALESCE(
            definition.unique_units,
            (definition.valid_time_from = 'job_provided')
        );
    END IF;

    -- Validate: prevent job_provided + unique_units=FALSE
    IF definition.valid_time_from = 'job_provided' AND NEW.unique_units = FALSE THEN
        RAISE EXCEPTION 'Cannot set unique_units=FALSE for a job_provided import (definition %). All rows share the same time period, so duplicate units are nonsensical.', definition.name;
    END IF;

    -- The job's data source fills every row whose file gives none (bsxvn7, admin.import_job_prepare),
    -- so a job takes its definition's data source only when it is in use here: a definition shipped
    -- with a data source the installation has replaced (data_source_custom disables the shipped ones)
    -- gives no data source, rather than one every row would be warned about.
    IF NEW.default_data_source_code IS NULL AND definition.data_source_id IS NOT NULL THEN
        SELECT ds.code
        INTO NEW.default_data_source_code
        FROM public.data_source_enabled AS ds
        WHERE ds.id = definition.data_source_id;
    END IF;

    -- dbmsxy: what an empty cell does is the definition's answer unless the job states its own.
    NEW.empty_cells := COALESCE(NEW.empty_cells, definition.empty_cells);
    NEW.date_format := COALESCE(NEW.date_format, definition.date_format);
    -- And which units it may touch, the definition's unless the job chooses (owner 2026-12-02 13:44).
    NEW.strategy := COALESCE(NEW.strategy, definition.strategy);

    -- Set the user_id from the current authenticated user
    IF NEW.user_id IS NULL THEN
        NEW.user_id := auth.uid();
    END IF;

    -- Set expires_at based on created_at and definition's retention period
    NEW.expires_at := NEW.created_at + COALESCE(definition.default_retention_period, '18 months'::INTERVAL);

    -- Pre-calculate max priorities from the snapshot for weighted progress calculation
    SELECT MAX((s->>'priority')::int)
    INTO NEW.max_analysis_priority
    FROM jsonb_array_elements(v_snapshot->'import_step_list') s
    WHERE s->>'analyse_procedure' IS NOT NULL;


    NEW.definition_snapshot := v_snapshot;
    RETURN NEW;
END;
$function$;

CREATE FUNCTION public.import_job_analyse_again(job_id integer)
 RETURNS public.import_job
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $import_job_analyse_again$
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
$import_job_analyse_again$;

COMMENT ON FUNCTION public.import_job_analyse_again(integer) IS
'Analyses all rows of an import job again, in place, after the system was fixed (a code, an exemption, the definition). The job keeps its id, settings and file; nothing of the earlier analysis stays, so the result is that of a new job with the same rows and settings (public.import_job_clone_settings_and_upload, which is how two runs are compared). Allowed after analysis and before approval: a job waiting for review, or whose analysis failed; refused (check_violation) once approved, rejected, processing, finished or cancelled. Only the job''s user or an admin. The job goes back to waiting_for_upload with the definition as it is now, its tables made again and its rows loaded in file order, which queues it.';

GRANT EXECUTE ON FUNCTION public.import_job_analyse_again(integer) TO authenticated;

END;
