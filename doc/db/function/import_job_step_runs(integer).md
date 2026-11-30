```sql
CREATE OR REPLACE FUNCTION import.job_step_runs(p_job_id integer)
 RETURNS TABLE(step_id integer, runs boolean, reason text)
 LANGUAGE sql
 STABLE
AS $function$
    -- Each step of the job's snapshot. A step that always runs gives its own reason; another runs
    -- when a used file column (import_job_column.use = 'used') fills one of its data columns.
    WITH job AS (
        SELECT j.definition_snapshot FROM public.import_job AS j WHERE j.id = p_job_id
    ), step AS (
        SELECT (st->>'id')::integer AS id, (st->>'priority')::integer AS priority, s.runs, s.runs_reason
          FROM job CROSS JOIN LATERAL jsonb_array_elements(job.definition_snapshot->'import_step_list') AS st
          JOIN public.import_step AS s ON s.id = (st->>'id')::integer
    ), carried AS (
        SELECT (dc->>'step_id')::integer AS step_id, string_agg(jc.column_name, ', ' ORDER BY jc.ordinal) AS columns
          FROM job CROSS JOIN LATERAL jsonb_array_elements(job.definition_snapshot->'import_data_column_list') AS dc
          JOIN public.import_job_column AS jc
            ON jc.job_id = p_job_id AND jc.use = 'used' AND jc.data_column = dc->>'column_name'
         GROUP BY 1
    )
    SELECT step.id,
           step.runs = 'always' OR carried.columns IS NOT NULL,
           CASE WHEN step.runs = 'always' THEN step.runs_reason
                WHEN carried.columns IS NOT NULL THEN 'The file has ' || carried.columns
                ELSE 'The file has none of its columns' END
      FROM step LEFT JOIN carried ON carried.step_id = step.id
     ORDER BY step.priority, step.id;
$function$
```
