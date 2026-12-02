```sql
CREATE OR REPLACE FUNCTION admin.external_ident_rule_sql(ident_type external_ident_type, value_sql text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_function regprocedure;
    v_function_sql text := 'NULL';
    v_expression_sql text := '';
    v_comment text;
BEGIN
    IF ident_type.value_expression IS NULL AND ident_type.check_function IS NULL THEN
        RETURN NULL;
    END IF;
    IF ident_type.value_expression IS NOT NULL THEN
        v_expression_sql := format('WHEN NOT (%1$s ~ %2$L) THEN %3$L',
            value_sql, ident_type.value_expression,
            COALESCE(ident_type.rule_message, ident_type.code || ': does not match ' || ident_type.value_expression));
    END IF;
    IF ident_type.check_function IS NOT NULL THEN
        v_function := admin.ident_check_function_resolve(ident_type.check_function);
        SELECT format('%I.%I', n.nspname, p.proname), obj_description(p.oid, 'pg_proc')
          INTO v_function_sql, v_comment
          FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
         WHERE p.oid = v_function;
        -- A NULL reason (valid) makes the whole concatenation NULL.
        v_function_sql := format('%1$L || (%2$s(%3$s))::text || %4$L',
            ident_type.code || ': ', v_function_sql, value_sql,
            CASE WHEN v_comment IS NULL THEN '' ELSE ' (' || v_comment || ')' END);
    END IF;
    RETURN format('CASE WHEN %1$s IS NULL THEN NULL %2$s ELSE %3$s END', value_sql, v_expression_sql, v_function_sql);
END;
$function$
```
