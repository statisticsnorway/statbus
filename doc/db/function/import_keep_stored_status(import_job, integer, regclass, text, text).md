```sql
CREATE OR REPLACE PROCEDURE import.keep_stored_status(IN job import_job, IN p_batch_seq integer, IN p_target regclass, IN p_id_column text, IN p_phase text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_status_given text;
BEGIN
    IF p_phase = 'capture' THEN
        IF to_regclass('pg_temp.temp_kept_status') IS NOT NULL THEN DROP TABLE temp_kept_status; END IF;
        -- A definition without the status step gives no status in any row.
        v_status_given := CASE WHEN EXISTS (
                SELECT 1 FROM pg_catalog.pg_attribute AS a
                 WHERE a.attrelid = format('public.%I', job.data_table_name)::regclass
                   AND a.attname = 'status_code_raw' AND NOT a.attisdropped)
            THEN 'dt.status_code_raw IS NOT NULL' ELSE 'false' END;
        EXECUTE format($$
            CREATE TEMP TABLE temp_kept_status ON COMMIT DROP AS
            SELECT row_number() OVER (ORDER BY u.id, u.valid_from) AS row_id,
                   u.id,
                   greatest(u.valid_from, dt.valid_from) AS valid_from,
                   least(u.valid_until, dt.valid_until) AS valid_until,
                   u.status_id, u.edit_by_user_id, u.edit_at, u.edit_comment
              FROM public.%1$I AS dt
              JOIN %2$s AS u ON u.id = dt.%3$I
               AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until)
             WHERE dt.batch_seq = $1 AND dt.action = 'use' AND dt.%3$I IS NOT NULL
               AND NOT (%4$s)
               AND NOT (daterange(dt.valid_from, dt.valid_until) <@ (SELECT range_agg(s.valid_range) FROM %2$s AS s WHERE s.id = dt.%3$I));
        $$, job.data_table_name /* %1$I */, p_target /* %2$s */, p_id_column /* %3$I */, v_status_given /* %4$s */)
        USING p_batch_seq;
    ELSIF p_phase = 'restore' THEN
        IF to_regclass('pg_temp.temp_kept_status') IS NULL OR NOT EXISTS (SELECT 1 FROM temp_kept_status) THEN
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
