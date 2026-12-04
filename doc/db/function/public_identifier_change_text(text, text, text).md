```sql
CREATE OR REPLACE FUNCTION public.identifier_change_text(code text, old_value text, new_value text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT CASE
        WHEN identifier_change_text.old_value IS NULL
            THEN format('%s %s added', identifier_change_text.code, identifier_change_text.new_value)
        WHEN identifier_change_text.new_value IS NULL
            THEN format('%s %s removed', identifier_change_text.code, identifier_change_text.old_value)
        ELSE format('%s %s → %s', identifier_change_text.code, identifier_change_text.old_value, identifier_change_text.new_value)
    END;
$function$
```
