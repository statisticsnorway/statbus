```sql
CREATE OR REPLACE FUNCTION public.external_ident_value_error(ident_type external_ident_type, value text)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE
        WHEN ident_type.value_expression IS NULL OR value IS NULL OR value ~ ident_type.value_expression THEN NULL
        ELSE COALESCE(ident_type.rule_message, ident_type.code || ': does not match ' || ident_type.value_expression)
    END
$function$
```
