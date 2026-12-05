```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_conflicts(p_job_id integer)
 RETURNS TABLE(row_id integer)
 LANGUAGE sql
 STABLE
AS $function$
    SELECT f.row_id
      FROM import.job_identifier_findings(p_job_id) AS f
     WHERE f.held_by_id IS NOT NULL
     GROUP BY f.row_id
    HAVING count(DISTINCT (f.held_by_type, f.held_by_id)) > 1
     ORDER BY f.row_id;
$function$
```
