```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_mismatch_file(p_job_id integer)
 RETURNS TABLE(row_id integer, line_no bigint, line jsonb)
 LANGUAGE sql
 STABLE
AS $function$
    SELECT m.row_id, m.line_no,
           jsonb_build_object('failed_row', m.row_id::text, 'unit_type', m.unit_type::text, 'name', m.name, 'notes', NULL)
           -- An identifier that agrees goes in its own column; where its type differs in another row, that is
           -- the column for the right value, so the row is found by it and changes nothing of that type.
           || COALESCE((SELECT jsonb_object_agg(i.key, i.value) FROM jsonb_each_text(m.identifiers) AS i), '{}'::jsonb)
           || COALESCE((SELECT jsonb_object_agg(x.col, x.val)
                          FROM jsonb_each(m.mismatches) AS k,
                               LATERAL (VALUES (k.key || '_existing', k.value->>'existing'),
                                               (k.key || '_upload', k.value->>'upload'),
                                               -- The right value starts empty: a line left so is not decided.
                                               (k.key, NULL)) AS x(col, val)), '{}'::jsonb)
      FROM public.import_job_identifier_mismatches(p_job_id)
           WITH ORDINALITY AS m(row_id, unit_type, unit_id, name, identifiers, mismatches, line_no)
     ORDER BY m.line_no;
$function$
```
