```sql
CREATE OR REPLACE FUNCTION admin.import_job_state_file_columns(p_job_id integer, p_column_names text[])
 RETURNS SETOF import_job_column
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'admin', 'pg_temp'
AS $function$
DECLARE
    v_job public.import_job;
    v_role text;
    v_repeated text[];
    v_inserting boolean;
    v_missing text[];
    v_col text;
    v_upload_changed boolean := false;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    -- The caller must be allowed to change this job: the job owner or an admin.
    -- Inside SECURITY DEFINER current_user is the owner, so the caller's role
    -- is read from the role setting (SET ROLE by PostgREST or test.set_user_from_email);
    -- 'none' means no SET ROLE, i.e. a direct superuser session such as a migration.
    v_role := current_setting('role', true);
    IF NOT (
        (v_role = 'none' AND (SELECT rolsuper FROM pg_roles WHERE rolname = session_user))
        OR (v_role <> 'none' AND pg_has_role(v_role::name, 'admin_user', 'MEMBER'))
        OR v_job.user_id = (SELECT u.id FROM auth.user AS u WHERE u.email = v_role)
    ) THEN
        RAISE EXCEPTION 'Not allowed to change import job %', p_job_id USING ERRCODE = 'insufficient_privilege';
    END IF;

    -- The header is the file's until its rows arrive; a header stated again before then replaces it.
    IF v_job.state <> 'waiting_for_upload' THEN
        RAISE EXCEPTION 'The columns of import job % (%) cannot change: its file has been uploaded', p_job_id, v_job.slug
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;

    SELECT array_agg(DISTINCT trim(c) ORDER BY trim(c)) INTO v_repeated
      FROM unnest(p_column_names) AS c
     WHERE trim(c) <> ''
     GROUP BY trim(c) HAVING count(*) > 1;
    IF v_repeated IS NOT NULL THEN
        RAISE EXCEPTION 'The file''s header names % more than once', array_to_string(v_repeated, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    -- What the job's strategy requires of a file, per step (import_data_column.file_requires):
    -- a step is missing when the header has none of the source columns that meet it.
    v_inserting := v_job.strategy IN ('insert_only', 'insert_or_update');
    WITH required AS (
        SELECT (item.target_data_column->>'step_id')::integer AS step_id,
               item.target_data_column->>'file_requires' AS file_requires,
               item.source_column->>'column_name' AS source_column,
               (item.source_column->>'priority')::integer AS source_priority
          FROM jsonb_to_recordset(COALESCE(v_job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
         WHERE item.source_column IS NOT NULL
           AND item.target_data_column->>'purpose' = 'source_input'
           AND (item.target_data_column->>'file_requires' = 'one_of_step'
                OR (v_inserting AND item.target_data_column->>'file_requires' = 'one_of_step_when_inserting'))
    ), missing AS (
        SELECT r.step_id, r.file_requires, array_agg(r.source_column ORDER BY r.source_priority) AS columns
          FROM required AS r
         GROUP BY r.step_id, r.file_requires
        HAVING NOT bool_or(r.source_column = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c))
    )
    SELECT array_agg(
               CASE WHEN cardinality(m.columns) = 1 THEN m.columns[1] ELSE 'one of ' || array_to_string(m.columns, ', ') END
               || CASE m.file_requires WHEN 'one_of_step' THEN ' (to name each unit)'
                                       ELSE ' (a new unit gets it no other way)' END
               ORDER BY m.file_requires, m.step_id)
      INTO v_missing
      FROM missing AS m;
    IF v_missing IS NOT NULL THEN
        RAISE EXCEPTION 'This file cannot be imported with %: it needs %.',
                v_job.definition_snapshot->'import_definition'->>'name', array_to_string(v_missing, '; ')
            USING ERRCODE = 'check_violation',
                  HINT = CASE WHEN v_inserting
                              THEN 'Add the columns to the file, or, to change only units that exist, choose Update only under Advanced on the upload page.'
                              ELSE 'Add the columns to the file.' END;
    END IF;

    -- An identifier correction changes an identifier only where the file gives both the stored value
    -- and the new one: a pair <code>_existing and <code> (public.import_mode identifier_correction).
    IF v_job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction' AND NOT EXISTS (
        SELECT 1
          FROM public.external_ident_type_enabled AS eit
         WHERE eit.shape = 'regular'
           AND (eit.code || '_existing') = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c)
           AND eit.code::text = ANY (SELECT trim(c) FROM unnest(p_column_names) AS c)
    ) THEN
        RAISE EXCEPTION 'This file cannot be imported with %: it needs a pair of columns for an identifier it changes, <code>_existing and <code>, e.g. % and %.',
                v_job.definition_snapshot->'import_definition'->>'name',
                (SELECT eit.code || '_existing' FROM public.external_ident_type_enabled AS eit WHERE eit.shape = 'regular' ORDER BY eit.priority LIMIT 1),
                (SELECT eit.code FROM public.external_ident_type_enabled AS eit WHERE eit.shape = 'regular' ORDER BY eit.priority LIMIT 1)
            USING ERRCODE = 'check_violation',
                  HINT = 'Download the Identifier mismatch file of the failed job: that file has the pairs.';
    END IF;

    DELETE FROM public.import_job_column WHERE job_id = p_job_id;
    INSERT INTO public.import_job_column (job_id, ordinal, column_name, use, data_column, reason)
    SELECT p_job_id, u.ordinal, u.column_name, u.use, u.data_column, u.reason
      FROM import.file_column_uses(job => v_job, column_names => p_column_names) AS u;

    -- Which steps run for this file, and why (public.import_job_step).
    DELETE FROM public.import_job_step WHERE job_id = p_job_id;
    INSERT INTO public.import_job_step (job_id, step_id, runs, reason)
    SELECT p_job_id, s.step_id, s.runs, s.reason FROM import.job_step_runs(p_job_id) AS s;

    -- The upload table is the file as it is: it has the definition's source columns, and a column for
    -- each other column of the header. One added for a header stated before, and not in this one, goes.
    -- row_id is the table's own line number (admin.import_job_generate), not a file column.
    FOR v_col IN
        SELECT a.attname::text
          FROM pg_catalog.pg_attribute AS a
         WHERE a.attrelid = format('public.%I', v_job.upload_table_name)::regclass
           AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'row_id'
           AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_job.definition_snapshot->'import_source_column_list') AS sc
                            WHERE sc->>'column_name' = a.attname)
           AND NOT EXISTS (SELECT 1 FROM public.import_job_column AS jc
                            WHERE jc.job_id = p_job_id AND jc.column_name = a.attname)
         ORDER BY a.attnum
    LOOP
        EXECUTE format('ALTER TABLE public.%I DROP COLUMN %I', v_job.upload_table_name, v_col);
        v_upload_changed := true;
    END LOOP;
    FOR v_col IN
        SELECT jc.column_name
          FROM public.import_job_column AS jc
         WHERE jc.job_id = p_job_id
           AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute AS a
                            WHERE a.attrelid = format('public.%I', v_job.upload_table_name)::regclass
                              AND a.attname = jc.column_name AND a.attnum > 0 AND NOT a.attisdropped)
         ORDER BY jc.ordinal
    LOOP
        EXECUTE format('ALTER TABLE public.%I ADD COLUMN %I TEXT', v_job.upload_table_name, v_col);
        v_upload_changed := true;
    END LOOP;
    IF v_upload_changed THEN
        NOTIFY pgrst, 'reload schema';
    END IF;

    RETURN QUERY SELECT * FROM public.import_job_column WHERE job_id = p_job_id ORDER BY ordinal;
END;
$function$
```
