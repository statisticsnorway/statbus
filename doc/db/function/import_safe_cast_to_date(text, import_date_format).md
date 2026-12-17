```sql
CREATE OR REPLACE FUNCTION import.safe_cast_to_date(p_text_date text, p_format import_date_format, OUT p_value date, OUT p_error_message text)
 RETURNS record
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
BEGIN
    p_value := NULL;
    p_error_message := NULL;
    IF p_text_date IS NULL OR p_text_date = '' THEN
        RETURN;
    END IF;
    p_value := import.parse_date(p_text_date, p_format);
    IF p_value IS NULL THEN
        p_error_message := import.date_error_text(p_text_date, p_format);
    END IF;
END;
$function$
```
