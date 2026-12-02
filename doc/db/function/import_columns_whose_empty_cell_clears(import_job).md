```sql
CREATE OR REPLACE FUNCTION import.columns_whose_empty_cell_clears(job import_job)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE job.empty_cells
        WHEN 'patch' THEN ARRAY[]::text[]
        WHEN 'upsert' THEN (
            SELECT COALESCE(array_agg(DISTINCT jc.data_column), ARRAY[]::text[])
              FROM public.import_job_column AS jc
             WHERE jc.job_id = job.id AND jc.use = 'used')
    END;
$function$
```
