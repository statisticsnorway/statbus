```sql
CREATE OR REPLACE PROCEDURE import.clear_empty_cells(IN job import_job, IN p_batch_seq integer, IN p_target regclass, IN p_id_column text, IN p_error_key text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_clear_raw text[] := import.empty_cell_clear_columns(job);
    v_columns text[];
    v_select text;
    v_blank text;
    v_sql text;
BEGIN
    SELECT array_agg(c.key ORDER BY c.key),
           string_agg(format('CASE WHEN %1$s THEN NULL ELSE dt.%2$I END AS %2$I',
                (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r),
                c.key), ', ' ORDER BY c.key),
           string_agg('(' || (SELECT string_agg(format('dt.%I IS NULL', r), ' AND ') FROM jsonb_array_elements_text(c.value) AS r) || ')', ' OR ')
      INTO v_columns, v_select, v_blank
      FROM jsonb_each(import.clearable_unit_columns(p_target)) AS c
     WHERE EXISTS (SELECT 1 FROM jsonb_array_elements_text(c.value) AS r WHERE r = ANY (v_clear_raw));
    IF v_columns IS NULL THEN
        RETURN;
    END IF;

    IF to_regclass('pg_temp.temp_clear_empty_cells_source') IS NOT NULL THEN DROP TABLE temp_clear_empty_cells_source; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_clear_empty_cells_source ON COMMIT DROP AS
        SELECT dt.row_id AS data_row_id, dt.%1$I AS id, dt.valid_from, dt.valid_to, dt.valid_until,
               %2$s,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment
        FROM public.%3$I AS dt
        WHERE dt.batch_seq = $1 AND dt.action = 'use' AND dt.%1$I IS NOT NULL
          AND NOT dt.errors ? %4$L
          AND (%5$s);
    $$, p_id_column /* %1$I */, v_select /* %2$s */, job.data_table_name /* %3$I */, p_error_key /* %4$L */, v_blank /* %5$s */);
    EXECUTE v_sql USING p_batch_seq;
    IF NOT FOUND THEN
        RETURN;
    END IF;

    CALL sql_saga.temporal_merge(
        target_table => p_target,
        source_table => 'temp_clear_empty_cells_source'::regclass,
        primary_identity_columns => ARRAY['id'],
        mode => 'UPDATE_FOR_PORTION_OF',
        row_id_column => 'data_row_id'
    );

    EXECUTE format($$
        UPDATE public.%1$I AS dt
           SET errors = dt.errors || jsonb_build_object(%2$L, f.error_message),
               state = 'error'::public.import_data_state
          FROM pg_temp.temporal_merge_feedback AS f
         WHERE f.status = 'ERROR' AND dt.row_id = f.source_row_id;
    $$, job.data_table_name /* %1$I */, p_error_key /* %2$L */);
END;
$procedure$
```
