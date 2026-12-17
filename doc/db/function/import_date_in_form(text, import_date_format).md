```sql
CREATE OR REPLACE FUNCTION import.date_in_form(p_text text, p_format import_date_format)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE STRICT
AS $function$
    SELECT p_text ~ CASE p_format
        WHEN 'YYYY-MM-DD' THEN '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
        WHEN 'DD.MM.YYYY' THEN '^[0-9]{2}\.[0-9]{2}\.[0-9]{4}$'
        WHEN 'DD/MM/YYYY' THEN '^[0-9]{2}/[0-9]{2}/[0-9]{4}$'
        WHEN 'MM/DD/YYYY' THEN '^[0-9]{2}/[0-9]{2}/[0-9]{4}$'
    END;
$function$
```
