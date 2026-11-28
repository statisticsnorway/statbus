```sql
CREATE OR REPLACE PROCEDURE import.keep_stored_status(IN job import_job, IN p_batch_seq integer, IN p_target regclass, IN p_id_column text, IN p_phase text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_status_given text;
BEGIN
    IF p_phase = 'capture' THEN
        IF to_regclass('pg_temp.temp_unit_timeline') IS NOT NULL THEN DROP TABLE temp_unit_timeline; END IF;
        -- The source views read temp_status_fallback, so it lives for the session; they are
        -- rebuilt after this capture, so drop them first.
        IF to_regclass('pg_temp.temp_lu_source_view') IS NOT NULL THEN DROP VIEW pg_temp.temp_lu_source_view; END IF;
        IF to_regclass('pg_temp.temp_es_source_view') IS NOT NULL THEN DROP VIEW pg_temp.temp_es_source_view; END IF;
        IF to_regclass('pg_temp.temp_status_fallback') IS NOT NULL THEN DROP TABLE temp_status_fallback; END IF;
        IF to_regclass('pg_temp.temp_kept_status') IS NOT NULL THEN DROP TABLE temp_kept_status; END IF;
        -- A definition without the status step gives no status in any row.
        v_status_given := CASE WHEN EXISTS (
                SELECT 1 FROM pg_catalog.pg_attribute AS a
                 WHERE a.attrelid = format('public.%I', job.data_table_name)::regclass
                   AND a.attname = 'status_code_raw' AND NOT a.attisdropped)
            THEN 'dt.status_code_raw IS NOT NULL' ELSE 'false' END;

        -- The stored timeline, once, of each unit a row without a status names.
        EXECUTE format($$
            CREATE TEMP TABLE temp_unit_timeline ON COMMIT DROP AS
            SELECT u.id, range_agg(u.valid_range) AS timeline
              FROM %2$s AS u
             WHERE u.id IN (SELECT dt.%3$I FROM public.%1$I AS dt
                             WHERE dt.batch_seq = $1 AND dt.action = 'use' AND dt.%3$I IS NOT NULL AND NOT (%4$s))
             GROUP BY u.id;
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */, v_status_given /* %4$s */)
        USING p_batch_seq;

        EXECUTE format($$
            CREATE TEMP TABLE temp_status_fallback AS
            SELECT DISTINCT ON (dt.row_id) dt.row_id AS data_row_id, u.status_id
              FROM public.%1$I AS dt
              JOIN temp_unit_timeline AS ut ON ut.id = dt.%3$I
              JOIN %2$s AS u ON u.id = dt.%3$I
             WHERE dt.batch_seq = $1 AND dt.action = 'use'
               AND NOT (%4$s)
               AND NOT (daterange(dt.valid_from, dt.valid_until) <@ ut.timeline)
             ORDER BY dt.row_id, abs(u.valid_from - dt.valid_from), u.valid_from;
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */, v_status_given /* %4$s */)
        USING p_batch_seq;
        CREATE UNIQUE INDEX ON temp_status_fallback (data_row_id);

        -- The stored status of the stretches those rows already cover, edited by the row's job.
        EXECUTE format($$
            CREATE TEMP TABLE temp_kept_status ON COMMIT DROP AS
            SELECT row_number() OVER (ORDER BY u.id, u.valid_from, dt.row_id) AS row_id,
                   u.id,
                   greatest(u.valid_from, dt.valid_from) AS valid_from,
                   least(u.valid_until, dt.valid_until) AS valid_until,
                   u.status_id, dt.edit_by_user_id, dt.edit_at, dt.edit_comment
              FROM temp_status_fallback AS sf
              JOIN public.%1$I AS dt ON dt.row_id = sf.data_row_id
              JOIN %2$s AS u ON u.id = dt.%3$I
               AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until);
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */);
    ELSIF p_phase = 'restore' THEN
        IF NOT EXISTS (SELECT 1 FROM temp_kept_status) THEN
            RETURN;
        END IF;
        CALL sql_saga.temporal_merge(
            target_table => p_target,
            source_table => 'temp_kept_status'::regclass,
            primary_identity_columns => ARRAY['id'],
            mode => 'PATCH_FOR_PORTION_OF',
            row_id_column => 'row_id'
        );
    ELSE
        RAISE EXCEPTION 'import.keep_stored_status: unknown phase %', p_phase;
    END IF;
END;
$procedure$
```
