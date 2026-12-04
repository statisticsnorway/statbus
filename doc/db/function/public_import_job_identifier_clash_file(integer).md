```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_clash_file(p_job_id integer)
 RETURNS TABLE(row_id integer, line_no bigint, line jsonb)
 LANGUAGE sql
 STABLE
AS $function$
    WITH header AS (
        SELECT public.import_job_identifier_clash_columns(p_job_id) AS columns
    )
    SELECT c.row_id, c.line_no,
           jsonb_build_object('failed_row', c.row_id::text, 'fix', NULL, 'unit_type', c.unit_type::text, 'name', c.name, 'notes', NULL)
           -- An identifier that agrees goes in its own column; where its type clashes in another row, that is
           -- the column for the corrected value, so the row is found by it and changes nothing of that type.
           || COALESCE((SELECT jsonb_object_agg(i.key, i.value) FROM jsonb_each_text(c.identifiers) AS i), '{}'::jsonb)
           || COALESCE((SELECT jsonb_object_agg(x.col, x.val)
                          FROM jsonb_each(c.clashes) AS k,
                               LATERAL (VALUES (k.key || '_existing', k.value->>'existing'),
                                               (k.key || '_upload', k.value->>'upload'),
                                               -- The right value starts as the stored one: the person overwrites what is wrong.
                                               (k.key, k.value->>'existing')) AS x(col, val)), '{}'::jsonb)
      FROM public.import_job_identifier_clashes(p_job_id)
           WITH ORDINALITY AS c(row_id, unit_type, unit_id, name, identifiers, clashes, line_no), header
     ORDER BY c.line_no;
$function$
```
