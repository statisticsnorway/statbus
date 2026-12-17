```sql
CREATE OR REPLACE FUNCTION import.issues_text(p_issues jsonb, job import_job)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT COALESCE(string_agg(import.file_column_name(job, i.key) || ': ' || COALESCE(NULLIF(i.value, ''), 'missing'), '; ' ORDER BY i.key), '')
      FROM jsonb_each_text(COALESCE(p_issues, '{}'::jsonb)) AS i(key, value);
$function$
```
