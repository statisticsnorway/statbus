```sql
CREATE OR REPLACE FUNCTION import.patch_source_column(p_column text, p_id_column text, p_raw_columns text[], p_listed text[], p_required_in regclass DEFAULT NULL::regclass)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT format('CASE WHEN dt.%1$I IS NULL%2$s THEN dt.%3$I%4$s END AS %3$I',
        p_id_column,
        COALESCE((SELECT string_agg(format(' OR dt.%I IS NOT NULL', r), '' ORDER BY r)
                  FROM unnest(p_raw_columns) AS r WHERE r = ANY (p_listed)), ''),
        p_column,
        CASE WHEN p_required_in IS NOT NULL THEN format(
            -- A required value, for a row that reaches outside the unit's stored timeline: the
            -- merge inserts that stretch, which needs the value, so it takes the unit's own
            -- stored value nearest the row (import.keep_stored_status puts the stored value
            -- back on the stretches the unit already had). Inside the timeline it stays NULL (= keep).
            ' WHEN NOT (daterange(dt.valid_from, dt.valid_until) <@ (SELECT range_agg(u.valid_range) FROM %1$s AS u WHERE u.id = dt.%2$I))'
            ' THEN (SELECT u.%3$I FROM %1$s AS u WHERE u.id = dt.%2$I ORDER BY abs(u.valid_from - dt.valid_from), u.valid_from LIMIT 1)',
            p_required_in, p_id_column, p_column) ELSE '' END);
$function$
```
