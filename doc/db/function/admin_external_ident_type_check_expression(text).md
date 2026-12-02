```sql
CREATE OR REPLACE FUNCTION admin.external_ident_type_check_expression(value_expression text)
 RETURNS void
 LANGUAGE plpgsql
 IMMUTABLE
AS $function$
BEGIN
    IF value_expression IS NOT NULL THEN
        PERFORM '' ~ value_expression;
    END IF;
EXCEPTION WHEN invalid_regular_expression THEN
    RAISE EXCEPTION 'Invalid regular expression %: %', value_expression, SQLERRM
        USING ERRCODE = 'invalid_regular_expression';
END;
$function$
```
