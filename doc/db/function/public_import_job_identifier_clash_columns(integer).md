```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_clash_columns(p_job_id integer)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    WITH clash AS (
        SELECT c.identifiers, c.clashes FROM public.import_job_identifier_clashes(p_job_id) AS c
    ), code AS (
        SELECT DISTINCT k.code, eit.priority, true AS clashes
          FROM clash, jsonb_object_keys(clash.clashes) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
        UNION
        SELECT DISTINCT k.code, eit.priority, false
          FROM clash, jsonb_object_keys(clash.identifiers) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
    ), grouped AS (
        SELECT code.code, min(code.priority) AS priority, bool_or(code.clashes) AS clashes FROM code GROUP BY code.code
    )
    SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM clash) THEN ARRAY[]::text[] ELSE
           ARRAY['failed_row', 'fix', 'unit_type', 'name']
           || COALESCE((SELECT array_agg(g.code ORDER BY g.priority) FROM grouped AS g WHERE NOT g.clashes), ARRAY[]::text[])
           || COALESCE((SELECT array_agg(col ORDER BY g.priority, part)
                          FROM grouped AS g,
                               LATERAL (VALUES (1, g.code || '_existing'), (2, g.code || '_upload'), (3, g.code)) AS p(part, col)
                         WHERE g.clashes), ARRAY[]::text[])
           || ARRAY['notes'] END;
$function$
```
