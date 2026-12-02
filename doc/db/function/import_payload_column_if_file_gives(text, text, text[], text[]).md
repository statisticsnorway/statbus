```sql
CREATE OR REPLACE FUNCTION import.payload_column_if_file_gives(p_column text, p_id_column text, p_raw_columns text[], p_listed text[])
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    -- A payload column of the unit merge, or nothing when the file gives none of its raw columns:
    -- a column absent from the merge source is untouched (its stored value stays, and a stretch the
    -- merge adds takes the column default). A new unit (no id yet) takes the analysed value.
    SELECT CASE WHEN EXISTS (SELECT 1 FROM unnest(p_raw_columns) AS r WHERE r = ANY (p_listed))
                THEN format('dt.%1$I', p_column)
           END;
$function$
```
