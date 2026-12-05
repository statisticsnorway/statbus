```sql
CREATE OR REPLACE PROCEDURE import.process_identifier_correction(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
BEGIN
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;

    -- Each stored identifier a row changes: its right value differs from the stored one. Rows about the same
    -- unit may give it the same right value (analysis lets nothing else through): it changes once.
    IF to_regclass('pg_temp.ic_change') IS NOT NULL THEN DROP TABLE ic_change; END IF;
    EXECUTE format($$
        CREATE TEMP TABLE ic_change ON COMMIT DROP AS
        SELECT dt.row_id, dt.unit_type::public.statistical_unit_type AS unit_type, dt.unit_id, dt.notes_raw AS notes,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
               c.value->>'code' AS code, (c.value->>'type_id')::integer AS type_id, c.value->>'existing' AS existing,
               c.value->>'new' AS new_value, c.ordinality
          FROM public.%1$I AS dt,
               jsonb_array_elements(dt.changes) WITH ORDINALITY AS c(value, ordinality)
         WHERE dt.action = 'use' AND (c.value->>'new') IS DISTINCT FROM (c.value->>'existing')
    $$, v_job.data_table_name);

    -- First every replaced value goes, then the new ones come: a value two units swap is free when it is written.
    DELETE FROM public.external_ident AS ei
     USING ic_change AS c
     WHERE ei.type_id = c.type_id AND ei.shape = 'regular' AND ei.ident = c.existing
       AND import.identifier_unit_type(ei) = c.unit_type AND import.identifier_unit_id(ei) = c.unit_id;

    INSERT INTO public.external_ident (type_id, shape, ident, legal_unit_id, establishment_id, enterprise_id, power_group_id,
                                       edit_by_user_id, edit_at, edit_comment)
    SELECT DISTINCT ON (c.unit_type, c.unit_id, c.type_id) c.type_id, 'regular', c.new_value,
           CASE WHEN c.unit_type = 'legal_unit' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'establishment' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'enterprise' THEN c.unit_id END,
           CASE WHEN c.unit_type = 'power_group' THEN c.unit_id END,
           c.edit_by_user_id, c.edit_at, c.edit_comment
      FROM ic_change AS c
     WHERE c.new_value IS NOT NULL
     ORDER BY c.unit_type, c.unit_id, c.type_id, c.row_id;

    -- Each unit's notes keep what they say and add what changed and why, once per different line.
    MERGE INTO public.unit_notes AS un
    USING (
        SELECT n.unit_type, n.unit_id, string_agg(n.line, E'\n\n' ORDER BY n.row_id) AS lines,
               (array_agg(n.edit_by_user_id ORDER BY n.row_id DESC))[1] AS edit_by_user_id,
               max(n.edit_at) AS edit_at, (array_agg(n.edit_comment ORDER BY n.row_id DESC))[1] AS edit_comment
          FROM (SELECT DISTINCT ON (l.unit_type, l.unit_id, l.line) l.*
                  FROM (SELECT c.row_id, c.unit_type, c.unit_id, c.edit_by_user_id, c.edit_at, c.edit_comment,
                               string_agg(public.identifier_change_text(c.code, c.existing, c.new_value),
                                          ', ' ORDER BY c.ordinality) || ': ' || min(c.notes) AS line
                          FROM ic_change AS c
                         GROUP BY c.row_id, c.unit_type, c.unit_id, c.edit_by_user_id, c.edit_at, c.edit_comment) AS l
                 ORDER BY l.unit_type, l.unit_id, l.line, l.row_id) AS n
         GROUP BY n.unit_type, n.unit_id
    ) AS s
    ON COALESCE(un.legal_unit_id, -1) = CASE WHEN s.unit_type = 'legal_unit' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.establishment_id, -1) = CASE WHEN s.unit_type = 'establishment' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.enterprise_id, -1) = CASE WHEN s.unit_type = 'enterprise' THEN s.unit_id ELSE -1 END
       AND COALESCE(un.power_group_id, -1) = CASE WHEN s.unit_type = 'power_group' THEN s.unit_id ELSE -1 END
    WHEN MATCHED THEN
        UPDATE SET notes = un.notes || E'\n\n' || s.lines, edit_by_user_id = s.edit_by_user_id,
                   edit_at = s.edit_at, edit_comment = s.edit_comment
    WHEN NOT MATCHED THEN
        INSERT (notes, legal_unit_id, establishment_id, enterprise_id, power_group_id, edit_by_user_id, edit_at, edit_comment)
        VALUES (s.lines,
                CASE WHEN s.unit_type = 'legal_unit' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'establishment' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'enterprise' THEN s.unit_id END,
                CASE WHEN s.unit_type = 'power_group' THEN s.unit_id END,
                s.edit_by_user_id, s.edit_at, s.edit_comment);
END;
$procedure$
```
