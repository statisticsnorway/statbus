```sql
CREATE OR REPLACE FUNCTION import.parse_date(p_text text, p_format import_date_format)
 RETURNS date
 LANGUAGE plpgsql
 IMMUTABLE STRICT
AS $function$
DECLARE
    v_part text[];
BEGIN
    -- infinity is how an open end is written (a job's default_valid_to), in every format.
    IF p_text IN ('infinity', '-infinity') THEN
        RETURN p_text::date;
    END IF;
    v_part := regexp_match(p_text, CASE p_format
        WHEN 'YYYY-MM-DD' THEN '^([0-9]{4})-([0-9]{2})-([0-9]{2})$'
        WHEN 'DD.MM.YYYY' THEN '^([0-9]{2})\.([0-9]{2})\.([0-9]{4})$'
        WHEN 'DD/MM/YYYY' THEN '^([0-9]{2})/([0-9]{2})/([0-9]{4})$'
        WHEN 'MM/DD/YYYY' THEN '^([0-9]{2})/([0-9]{2})/([0-9]{4})$'
    END);
    IF v_part IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN CASE p_format
        WHEN 'YYYY-MM-DD' THEN make_date(v_part[1]::int, v_part[2]::int, v_part[3]::int)
        WHEN 'MM/DD/YYYY' THEN make_date(v_part[3]::int, v_part[1]::int, v_part[2]::int)
        ELSE make_date(v_part[3]::int, v_part[2]::int, v_part[1]::int)
    END;
EXCEPTION WHEN data_exception THEN
    -- Not a real day, such as 2010-02-31 or month 13.
    RETURN NULL;
END;
$function$
```
