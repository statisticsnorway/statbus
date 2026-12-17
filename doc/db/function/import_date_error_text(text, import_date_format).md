```sql
CREATE OR REPLACE FUNCTION import.date_error_text(p_text text, p_format import_date_format)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT CASE WHEN import.date_in_form(p_text, p_format)
                THEN p_text || ' is not a real day'
                ELSE p_text || ' is not a date in the form ' || p_format::text END;
$function$
```
