```sql
CREATE OR REPLACE FUNCTION import.patch_source_column(p_column text, p_id_column text, p_raw_columns text[], p_listed text[], p_gap_fallback text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT format('CASE WHEN dt.%1$I IS NULL%2$s THEN dt.%3$I%4$s END AS %3$I',
        p_id_column,
        COALESCE((SELECT string_agg(format(' OR dt.%I IS NOT NULL', r), '' ORDER BY r)
                  FROM unnest(p_raw_columns) AS r WHERE r = ANY (p_listed)), ''),
        p_column,
        -- A required value of a row reaching outside the unit's stored timeline: the merge
        -- inserts that stretch, which needs the value (import.keep_stored_status computes it).
        CASE WHEN p_gap_fallback IS NOT NULL
             THEN format(' ELSE %1$s', p_gap_fallback) ELSE '' END);
$function$
```
