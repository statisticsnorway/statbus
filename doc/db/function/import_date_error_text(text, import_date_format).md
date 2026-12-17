```sql
CREATE OR REPLACE FUNCTION import.date_error_text(p_text text, p_format import_date_format)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT p_text || ' is not a date in the form ' || p_format::text;
$function$
```
