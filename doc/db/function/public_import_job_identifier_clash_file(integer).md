```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_clash_file(p_job_id integer)
 RETURNS TABLE(row_id integer, line jsonb)
 LANGUAGE sql
 STABLE
AS $function$
    WITH header AS (
        SELECT public.import_job_identifier_clash_columns(p_job_id) AS columns
    )
    SELECT c.row_id,
           jsonb_build_object('failed_row', c.row_id::text, 'unit_type', c.unit_type::text, 'name', c.name, 'notes', NULL)
           -- An identifier that agrees goes in its own column; where its type clashes in another row, that is
           -- the column for the corrected value, so the row is found by it and changes nothing of that type.
           || COALESCE((SELECT jsonb_object_agg(i.key, i.value) FROM jsonb_each_text(c.identifiers) AS i), '{}'::jsonb)
           || COALESCE((SELECT jsonb_object_agg(x.col, x.val)
                          FROM jsonb_each(c.clashes) AS k,
                               LATERAL (VALUES (k.key || '_existing', k.value->>'existing'),
                                               (k.key || '_upload', k.value->>'upload'),
                                               (k.key, NULL)) AS x(col, val)), '{}'::jsonb)
      FROM public.import_job_identifier_clashes(p_job_id) AS c, header
     ORDER BY c.row_id;
$function$
```
