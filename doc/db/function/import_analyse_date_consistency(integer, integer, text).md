```sql
CREATE OR REPLACE PROCEDURE import.analyse_date_consistency(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_update_count INT := 0;
    -- The keys this step owns. They are real source_input column names, so the
    -- import UI (ErrorDisplay strips the _raw suffix) shows a meaningful field label.
    -- A unit exists on [GREATEST(valid_from, birth_date), LEAST(valid_until, death_date))
    -- (public.unit_existence_from/_until): birth_date is its first day, death_date its first
    -- day gone. Each rule refuses a row in which that window is empty or that states an event
    -- outside the row, and names the columns to correct. Each cell's message (42ffhx) starts
    -- with that cell's column and value, then the reason, then the fix; the row already shows
    -- its number, name and identifiers:
    --   B birth_date >= valid_until: birth_date and the window end (valid_to);
    --   later year: birth_date in a later year than valid_from: birth_date and valid_from;
    --   E death_date <= valid_from: death_date and the window start (valid_from);
    --   F birth_date >= death_date (d1jd65): birth_date and death_date, equal dates mean the
    --     unit never exists;
    --   A birth_date after the day analysis starts (d1jd65): birth_date, a birth cannot be
    --     received from the future; the same day is fine;
    --   D death_date > valid_until (d1jd65): death_date and valid_to; death_date = valid_until
    --     ends the row at the death, which is counted in that row.
    v_error_keys_arr TEXT[] := ARRAY['birth_date_raw', 'death_date_raw', 'valid_from_raw', 'valid_to_raw'];
    -- Rule A's today: the day analysis started, in the installation's time zone (the
    -- database's TimeZone setting).
    v_analysis_on DATE;
BEGIN
    RAISE DEBUG '[Job %] analyse_date_consistency (Batch): Starting analysis for batch_seq %', p_job_id, p_batch_seq;

    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    v_analysis_on := (COALESCE(v_job.analysis_start_at, now()) AT TIME ZONE current_setting('TimeZone'))::DATE;

    SELECT * INTO v_step
    FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list')
    WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_date_consistency: step % not found in snapshot', p_job_id, p_step_code;
    END IF;

    -- The rule needs both life dates. A definition whose data table has neither
    -- (a definition without a unit step) has nothing to check: advance only.
    IF EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc
        WHERE idc->>'column_name' = 'birth_date_raw' AND idc->>'purpose' = 'source_input'
    ) AND EXISTS (
        SELECT 1
        FROM jsonb_array_elements(v_job.definition_snapshot->'import_data_column_list') AS idc
        WHERE idc->>'column_name' = 'death_date_raw' AND idc->>'purpose' = 'source_input'
    ) THEN
        -- The owner's read: each birth_date and death_date cell of every row of the batch is read
        -- once, in the job's form (import.safe_cast_to_date), into the typed birth_date and
        -- death_date the later steps take. A cell that cannot be read is the row's error under its
        -- own column, and the row is skipped; import.job_date_failure_message then fails the job
        -- once analysis is done.
        v_sql := format($SQL$
            UPDATE public.%1$I AS dt SET
                birth_date = b.p_value,
                death_date = d.p_value,
                state = CASE WHEN b.p_error_message IS NOT NULL OR d.p_error_message IS NOT NULL
                             THEN 'error'::public.import_data_state ELSE dt.state END,
                action = CASE WHEN b.p_error_message IS NOT NULL OR d.p_error_message IS NOT NULL
                              THEN 'skip'::public.import_row_action_type ELSE dt.action END,
                errors = (COALESCE(dt.errors, '{}'::jsonb) - ARRAY['birth_date_raw', 'death_date_raw'])
                         || jsonb_strip_nulls(jsonb_build_object('birth_date_raw', b.p_error_message,
                                                                 'death_date_raw', d.p_error_message))
            FROM public.%1$I AS src
            CROSS JOIN LATERAL import.safe_cast_to_date(src.birth_date_raw, %2$L) AS b
            CROSS JOIN LATERAL import.safe_cast_to_date(src.death_date_raw, %2$L) AS d
            WHERE src.row_id = dt.row_id AND src.batch_seq = $1;
        $SQL$, v_data_table_name /* %1$I */, v_job.date_format /* %2$L */);
        EXECUTE v_sql USING p_batch_seq;

        v_sql := format($SQL$
            WITH batch AS (
                SELECT dt.row_id,
                       dt.valid_from,
                       dt.valid_to,
                       dt.valid_until,
                       dt.birth_date,
                       dt.death_date
                FROM public.%1$I AS dt
                WHERE dt.batch_seq = $1
                  AND dt.action IS DISTINCT FROM 'skip'
            ),
            checked AS (
                SELECT b.*,
                       (b.birth_date IS NOT NULL AND b.valid_until IS NOT NULL AND b.birth_date >= b.valid_until) AS born_after_window,
                       -- f2gx3m: a unit valid from a year is born in that year or before it.
                       (b.birth_date IS NOT NULL AND b.valid_from IS NOT NULL AND b.birth_date < b.valid_until
                        AND extract(year FROM b.valid_from) < extract(year FROM b.birth_date)) AS born_in_later_year,
                       (b.death_date IS NOT NULL AND b.valid_from IS NOT NULL AND b.death_date <= b.valid_from) AS died_before_window,
                       -- F: the existence window [birth_date, death_date) is empty.
                       (b.birth_date IS NOT NULL AND b.death_date IS NOT NULL AND b.death_date <= b.birth_date) AS born_on_or_after_death,
                       -- A: existence cannot start after the day analysis starts.
                       (b.birth_date IS NOT NULL AND %4$L::DATE < b.birth_date) AS born_after_analysis,
                       -- D: the death, the end of existence, is after the row's period.
                       (b.death_date IS NOT NULL AND b.valid_until IS NOT NULL AND b.valid_until < b.death_date) AS died_after_window
                FROM batch AS b
            ),
            described AS (
                SELECT c.*,
                       c.valid_from::TEXT || ' to ' || c.valid_to::TEXT AS period_text
                FROM checked AS c
            ),
            messages AS (
                SELECT d.row_id,
                       (d.born_after_window OR d.born_in_later_year) AS born_after_window,
                       d.died_before_window,
                       (d.born_on_or_after_death OR d.born_after_analysis OR d.died_after_window) AS refused_d1jd65,
                       CASE WHEN d.born_in_later_year AND NOT d.born_after_window THEN
                           'birth_date ' || d.birth_date::TEXT || ' is in a later year than valid_from ' || d.valid_from::TEXT
                           || '. A unit valid from a year is born in that year or before it. Correct birth_date or valid_from.'
                       END AS later_year_message,
                       CASE WHEN d.born_in_later_year AND NOT d.born_after_window THEN
                           'valid_from ' || d.valid_from::TEXT || ' is in an earlier year than birth_date ' || d.birth_date::TEXT
                           || '. A unit valid from a year is born in that year or before it. Correct birth_date or valid_from.'
                       END AS later_year_valid_from_message,
                       CASE WHEN d.born_after_window THEN
                           'birth_date ' || d.birth_date::TEXT || ' is after this row''s period, ' || d.period_text
                           || ', so the unit does not exist in it. Correct birth_date or the period.'
                       END AS birth_message,
                       CASE WHEN d.born_after_window THEN
                           'valid_to ' || d.valid_to::TEXT || ' ends before birth_date ' || d.birth_date::TEXT
                           || ', so the unit does not exist in this row''s period. Correct birth_date or the period.'
                       END AS birth_valid_to_message,
                       CASE WHEN d.died_before_window THEN
                           'death_date ' || d.death_date::TEXT || ' is on or before the start of this row''s period, ' || d.period_text
                           || ', so the unit does not exist in it. Correct death_date or the period.'
                       END AS death_message,
                       CASE WHEN d.died_before_window THEN
                           'valid_from ' || d.valid_from::TEXT || ' is on or after death_date ' || d.death_date::TEXT
                           || ', so the unit does not exist in this row''s period. Correct death_date or the period.'
                       END AS death_valid_from_message,
                       CASE WHEN d.born_on_or_after_death THEN
                           'birth_date ' || d.birth_date::TEXT || ' is on or after death_date ' || d.death_date::TEXT
                           || ', so the unit never exists. Correct birth_date or death_date.'
                       END AS birth_death_message,
                       CASE WHEN d.born_on_or_after_death THEN
                           'death_date ' || d.death_date::TEXT || ' is on or before birth_date ' || d.birth_date::TEXT
                           || ', so the unit never exists. Correct birth_date or death_date.'
                       END AS death_birth_message,
                       CASE WHEN d.born_after_analysis THEN
                           'birth_date ' || d.birth_date::TEXT || ' is after ' || %4$L
                           || ', the day this import was analysed, so the birth has not happened yet. Correct birth_date.'
                       END AS future_birth_message,
                       CASE WHEN d.died_after_window THEN
                           'death_date ' || d.death_date::TEXT || ' is after this row''s period, ' || d.period_text
                           || '. A death belongs in the row whose period ends at it. Correct death_date or the period.'
                       END AS late_death_message,
                       CASE WHEN d.died_after_window THEN
                           'valid_to ' || d.valid_to::TEXT || ' ends before death_date ' || d.death_date::TEXT
                           || '. A death belongs in the row whose period ends at it. Correct death_date or the period.'
                       END AS late_death_valid_to_message
                FROM described AS d
            )
            UPDATE public.%1$I AS dt SET
                state = CASE
                            WHEN m.born_after_window OR m.died_before_window OR m.refused_d1jd65 THEN 'error'::public.import_data_state
                            ELSE dt.state
                        END,
                action = CASE
                            WHEN m.born_after_window OR m.died_before_window OR m.refused_d1jd65 THEN 'skip'::public.import_row_action_type
                            ELSE dt.action
                         END,
                errors = (COALESCE(dt.errors, '{}'::jsonb) - %2$L::TEXT[])
                         || jsonb_strip_nulls(jsonb_build_object(
                                'birth_date_raw', NULLIF(concat_ws(' ', COALESCE(m.birth_message, m.later_year_message), m.birth_death_message, m.future_birth_message), ''),
                                'valid_to_raw',   NULLIF(concat_ws(' ', m.birth_valid_to_message, m.late_death_valid_to_message), ''),
                                'death_date_raw', NULLIF(concat_ws(' ', m.death_message, m.death_birth_message, m.late_death_message), ''),
                                'valid_from_raw', NULLIF(concat_ws(' ', m.death_valid_from_message, m.later_year_valid_from_message), '')
                            )),
                last_completed_priority = %3$L
            FROM messages AS m
            WHERE dt.row_id = m.row_id;
        $SQL$,
            v_data_table_name                                                       /* %1$I */,
            v_error_keys_arr                                                        /* %2$L */,
            v_step.priority                                                         /* %3$L */,
            v_analysis_on                                                           /* %4$L */
        );
        RAISE DEBUG '[Job %] analyse_date_consistency: batch UPDATE SQL: %', p_job_id, v_sql;

        BEGIN
            EXECUTE v_sql USING p_batch_seq;
            GET DIAGNOSTICS v_update_count = ROW_COUNT;
            RAISE DEBUG '[Job %] analyse_date_consistency: checked % rows in batch_seq %', p_job_id, v_update_count, p_batch_seq;
        EXCEPTION WHEN OTHERS THEN
            RAISE WARNING '[Job %] analyse_date_consistency: error during batch update: %', p_job_id, SQLERRM;
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_date_consistency_batch_error', SQLERRM)::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            RETURN;
        END;
    ELSE
        RAISE DEBUG '[Job %] analyse_date_consistency: no birth_date_raw/death_date_raw columns; advancing priority only', p_job_id;
    END IF;

    -- Always advance every row of the batch, including rows already skipped by
    -- an earlier step, so the analysis pipeline cannot loop.
    v_sql := format($adv$
        UPDATE public.%1$I AS dt SET last_completed_priority = %2$L
        WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L
    $adv$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    EXECUTE v_sql USING p_batch_seq;

    RAISE DEBUG '[Job %] analyse_date_consistency (Batch): Finished for batch_seq %', p_job_id, p_batch_seq;
END;
$procedure$
```
