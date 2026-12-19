```sql
CREATE OR REPLACE FUNCTION admin.external_ident_rule_explanation(ident_type external_ident_type)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_comment text;
    v_parts text[] := ARRAY[]::text[];
BEGIN
    IF ident_type.value_expression IS NOT NULL THEN
        v_parts := v_parts || format('A value must match the regular expression %s.', ident_type.value_expression);
    END IF;
    IF ident_type.check_function IS NOT NULL THEN
        SELECT obj_description(admin.ident_check_function_resolve(ident_type.check_function), 'pg_proc') INTO v_comment;
        v_parts := v_parts || format('It is checked by %s: %s', ident_type.check_function,
                                     COALESCE(v_comment, 'no description.'));
    END IF;
    RETURN NULLIF(array_to_string(v_parts, ' '), '');
END;
$function$
```
