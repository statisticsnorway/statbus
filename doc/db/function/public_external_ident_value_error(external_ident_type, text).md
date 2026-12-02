```sql
CREATE OR REPLACE FUNCTION public.external_ident_value_error(ident_type external_ident_type, value text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_rule_sql text := admin.external_ident_rule_sql(ident_type, '$1');
    v_error text;
BEGIN
    IF v_rule_sql IS NULL OR value IS NULL THEN
        RETURN NULL;
    END IF;
    EXECUTE 'SELECT ' || v_rule_sql INTO v_error USING value;
    RETURN v_error;
END;
$function$
```
