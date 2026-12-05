```sql
CREATE OR REPLACE FUNCTION public.import_job_identifier_mismatch_columns(p_job_id integer)
 RETURNS text[]
 LANGUAGE sql
 STABLE
AS $function$
    WITH mismatch AS (
        SELECT m.identifiers, m.mismatches FROM public.import_job_identifier_mismatches(p_job_id) AS m
    ), code AS (
        SELECT DISTINCT k.code, eit.priority, true AS differs
          FROM mismatch, jsonb_object_keys(mismatch.mismatches) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
        UNION
        SELECT DISTINCT k.code, eit.priority, false
          FROM mismatch, jsonb_object_keys(mismatch.identifiers) AS k(code)
          JOIN public.external_ident_type AS eit ON eit.code = k.code
    ), grouped AS (
        SELECT code.code, min(code.priority) AS priority, bool_or(code.differs) AS differs FROM code GROUP BY code.code
    )
    SELECT CASE WHEN NOT EXISTS (SELECT 1 FROM mismatch) THEN ARRAY[]::text[] ELSE
           ARRAY['failed_row', 'unit_type', 'name']
           || COALESCE((SELECT array_agg(g.code ORDER BY g.priority) FROM grouped AS g WHERE NOT g.differs), ARRAY[]::text[])
           || COALESCE((SELECT array_agg(col ORDER BY g.priority, part)
                          FROM grouped AS g,
                               LATERAL (VALUES (1, g.code || '_existing'), (2, g.code || '_upload'), (3, g.code)) AS p(part, col)
                         WHERE g.differs), ARRAY[]::text[])
           || ARRAY['notes'] END;
$function$
```
