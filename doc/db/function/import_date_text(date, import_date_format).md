```sql
CREATE OR REPLACE FUNCTION import.date_text(p_date date, p_format import_date_format)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE STRICT
AS $function$
    SELECT CASE WHEN p_date IN ('infinity', '-infinity') THEN p_date::text
                ELSE to_char(p_date, CASE p_format WHEN 'YYYY-MM-DD' THEN 'YYYY-MM-DD' WHEN 'DD.MM.YYYY' THEN 'DD.MM.YYYY'
                                                   WHEN 'DD/MM/YYYY' THEN 'DD/MM/YYYY' WHEN 'MM/DD/YYYY' THEN 'MM/DD/YYYY' END) END;
$function$
```
