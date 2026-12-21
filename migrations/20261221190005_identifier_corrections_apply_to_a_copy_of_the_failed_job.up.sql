-- Building blocks for applying identifier corrections (6xfw8b): a job records the job it was made from,
-- a job is copied in whole or in part keeping its row numbers, a job's identifier error rows are named,
-- and an identifier correction job's right values are applied to a copy of a failed job.
BEGIN;

ALTER TABLE public.import_job
    ADD COLUMN derived_from_job_id integer REFERENCES public.import_job(id) ON DELETE SET NULL;
CREATE INDEX import_job_derived_from_job_id_idx ON public.import_job (derived_from_job_id);

COMMENT ON COLUMN public.import_job.derived_from_job_id IS
'The job this one was made from: the job a clone copies (public.import_job_clone_settings, public.import_job_clone_settings_and_upload), or the failed job an identifier correction job was created for. Read to offer what follows (Apply corrections to job ...) and shown as "Derived from job #N". Empty when the job was made on its own, or its source was deleted.';

-- The source of a clone is the job it was derived from.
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
$function$;

-- A clone keeps its source's row numbers, and may copy only some rows.
DROP FUNCTION public.import_job_clone_settings_and_upload(integer, text, public.import_review_mode);

CREATE FUNCTION public.import_job_clone_settings_and_upload(
    p_source_job_id integer,
    p_slug text DEFAULT NULL::text,
    p_review public.import_review_mode DEFAULT NULL::public.import_review_mode,
    p_row_ids integer[] DEFAULT NULL
)
 RETURNS public.import_job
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
$function$;

COMMENT ON FUNCTION public.import_job_clone_settings_and_upload(integer, text, public.import_review_mode, integer[]) IS
'A new job with the settings of a job (public.import_job_clone_settings) and its uploaded rows, or only the rows p_row_ids names, each keeping its row number. The new job is derived from the source (derived_from_job_id) and runs once the transaction commits.';

CREATE FUNCTION public.import_job_identifier_error_rows(p_job_id integer)
RETURNS integer[]
LANGUAGE plpgsql
STABLE
AS $import_job_identifier_error_rows$
DECLARE
    v_job public.import_job;
    v_rows integer[];
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    IF v_job.data_table_name IS NULL OR to_regclass(format('public.%I', v_job.data_table_name)) IS NULL THEN
        RETURN ARRAY[]::integer[];
    END IF;
    EXECUTE format($$SELECT COALESCE(array_agg(dt.row_id ORDER BY dt.row_id), ARRAY[]::integer[])
                       FROM public.%I AS dt
                      WHERE dt.state = 'error' AND dt.errors ?| $1$$, v_job.data_table_name)
       INTO v_rows
      USING (SELECT array_agg(eit.code || '_raw') FROM public.external_ident_type AS eit);
    RETURN v_rows;
END;
$import_job_identifier_error_rows$;

COMMENT ON FUNCTION public.import_job_identifier_error_rows(integer) IS
'The row numbers of a job''s rows that failed on an identifier: an error keyed by an identifier column (<code>_raw), as analysis records it when the row was run (an identifier mismatch, a conflict, a missing or duplicate identifier). Fixed later or not, they are the rows to run again: public.import_job_clone_settings_and_upload copies them.';

CREATE FUNCTION public.import_job_apply_identifier_corrections(p_job_id integer, p_correction_job_id integer)
RETURNS public.import_job
LANGUAGE plpgsql
AS $import_job_apply_identifier_corrections$
DECLARE
    v_job public.import_job;
    v_correction public.import_job;
    v_rows integer[];
    v_fix record;
    v_column text;
    v_new_job public.import_job;
BEGIN
    SELECT * INTO v_job FROM public.import_job AS j WHERE j.id = p_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_job_id;
    END IF;
    SELECT * INTO v_correction FROM public.import_job AS j WHERE j.id = p_correction_job_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Import job % not found', p_correction_job_id;
    END IF;
    IF v_correction.definition_snapshot->'import_definition'->>'mode' IS DISTINCT FROM 'identifier_correction' THEN
        RAISE EXCEPTION 'Job % (%) is not an identifier correction job', v_correction.id, v_correction.slug;
    END IF;
    IF v_correction.state <> 'finished' THEN
        RAISE EXCEPTION 'Identifier correction job % (%) has not finished: its stored identifiers are not all changed yet',
            v_correction.id, v_correction.slug;
    END IF;

    -- The right values: each row of the failed job a line is about, and the value it gives each identifier.
    IF to_regclass('pg_temp.aic_fix') IS NOT NULL THEN DROP TABLE aic_fix; END IF;
    EXECUTE format($$
        CREATE TEMP TABLE aic_fix ON COMMIT DROP AS
        SELECT btrim(dt.failed_row_raw)::integer AS row_id, c.value->>'code' AS code, c.value->>'new' AS new_value
          FROM public.%I AS dt, jsonb_array_elements(dt.changes) AS c(value)
         WHERE dt.action = 'use' AND NULLIF(btrim(dt.failed_row_raw), '') IS NOT NULL
    $$, v_correction.data_table_name);

    -- The rows to run again: those that failed on an identifier, and every row a right value is for.
    v_rows := ARRAY(SELECT DISTINCT r FROM unnest(public.import_job_identifier_error_rows(p_job_id)
                                                  || ARRAY(SELECT f.row_id FROM aic_fix AS f)) AS r ORDER BY r);
    IF cardinality(v_rows) = 0 THEN
        RAISE EXCEPTION 'Job % (%) has no rows that failed on an identifier, and the correction job gives it no right value',
            v_job.id, v_job.slug;
    END IF;

    v_new_job := public.import_job_clone_settings_and_upload(p_job_id, NULL, NULL, v_rows);

    -- Each right value written into the copy, in the file column the failed job read that identifier from.
    FOR v_fix IN SELECT f.row_id, f.code, f.new_value FROM aic_fix AS f ORDER BY f.row_id, f.code LOOP
        SELECT jc.column_name INTO v_column
          FROM public.import_job_column AS jc
         WHERE jc.job_id = p_job_id AND jc.data_column = v_fix.code || '_raw';
        IF v_column IS NULL THEN
            RAISE EXCEPTION 'Job % (%) has no file column for %: the right value for row % has nowhere to go',
                v_job.id, v_job.slug, v_fix.code, v_fix.row_id;
        END IF;
        EXECUTE format('UPDATE public.%I SET %I = $1 WHERE row_id = $2', v_new_job.upload_table_name, v_column)
          USING v_fix.new_value, v_fix.row_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Job % (%) has no row %: correction job % gives it a right value',
                v_job.id, v_job.slug, v_fix.row_id, v_correction.slug;
        END IF;
    END LOOP;

    UPDATE public.import_job AS j
       SET description = format('Job #%s run again with the identifier corrections of job #%s: %s',
                                v_job.id, v_correction.id, COALESCE(v_job.description, ''))
     WHERE j.id = v_new_job.id
    RETURNING * INTO v_new_job;
    RETURN v_new_job;
END;
$import_job_apply_identifier_corrections$;

COMMENT ON FUNCTION public.import_job_apply_identifier_corrections(integer, integer) IS
'Applies a finished identifier correction job to a job: a new job derived from it (public.import_job_clone_settings_and_upload) with its rows that failed on an identifier (public.import_job_identifier_error_rows) and the rows the correction job''s lines name in failed_row, each keeping its row number, and each right value of those lines written into the copy''s file column for that identifier. The job itself is left as it is. The correction job changed the stored identifiers whose right value differs when it ran, so the copy finds them as corrected. Applied again, it makes another copy; applied to another job, its right values go to that job''s rows.';

CREATE FUNCTION public.corrections_applied_job(job public.import_job)
RETURNS SETOF public.import_job
ROWS 1
LANGUAGE sql
STABLE
AS $corrections_applied_job$
    SELECT d.* FROM public.import_job AS d
     WHERE job.definition_snapshot->'import_definition'->>'mode' = 'identifier_correction'
       AND job.state = 'finished'
       AND d.derived_from_job_id = job.derived_from_job_id
       AND d.id > job.id
     ORDER BY d.id DESC
     LIMIT 1;
$corrections_applied_job$;

COMMENT ON FUNCTION public.corrections_applied_job(public.import_job) IS
'For a finished identifier correction job created for a failed job (derived_from_job_id), the newest job made from that failed job after the correction job was made (job ids order jobs by when they were made): the copy its corrections were applied to (public.import_job_apply_identifier_corrections), or a clone the person made instead. PostgREST embeds it as a to-one relationship, e.g. select=*,corrections_applied_job(id,slug). None while nothing follows, which is when the job page offers Apply corrections and the job list shows the job in full.';

END;
