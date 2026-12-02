```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_with_rule(type_code text, value_expression text, rule_message text)
 RETURNS external_ident_type
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
BEGIN
    SELECT * INTO v_type FROM public.external_ident_type AS t WHERE t.code = type_code;
    IF NOT FOUND THEN
        -- A type not created yet: the rule is tested on its own.
        v_type.code := type_code;
        v_type.shape := 'regular';
    END IF;
    v_type.value_expression := NULLIF(value_expression, '');
    v_type.rule_message := NULLIF(rule_message, '');
    PERFORM admin.external_ident_type_check_expression(v_type.value_expression);
    RETURN v_type;
END;
$function$
```
