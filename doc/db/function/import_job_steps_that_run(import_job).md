```sql
CREATE OR REPLACE FUNCTION import.job_steps_that_run(job import_job)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
AS $function$
    -- Kept in the snapshot's order, which settles steps of equal priority.
    SELECT COALESCE(jsonb_agg(st ORDER BY st_order), '[]'::jsonb)
      FROM jsonb_array_elements(job.definition_snapshot->'import_step_list') WITH ORDINALITY AS l(st, st_order)
     WHERE EXISTS (SELECT 1 FROM public.import_job_step AS js
                    WHERE js.job_id = job.id AND js.step_id = (st->>'id')::integer AND js.runs);
$function$
```
