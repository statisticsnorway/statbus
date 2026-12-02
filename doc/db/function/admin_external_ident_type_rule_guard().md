```sql
CREATE OR REPLACE FUNCTION admin.external_ident_type_rule_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_failing record;
    v_rule_sql text;
BEGIN
    NEW.value_expression := NULLIF(NEW.value_expression, '');
    NEW.rule_message := NULLIF(NEW.rule_message, '');
    NEW.check_function := NULLIF(NEW.check_function, '');
    PERFORM admin.external_ident_type_check_expression(NEW.value_expression);
    IF NEW.check_function IS NOT NULL THEN
        -- Stored in one spelling, schema-qualified, as public.ident_check_function lists it.
        SELECT format('%I.%I', n.nspname, p.proname) INTO NEW.check_function
          FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
         WHERE p.oid = admin.ident_check_function_resolve(NEW.check_function);
    END IF;
    IF NEW.value_expression IS NULL AND NEW.check_function IS NULL THEN
        NEW.rule_since := NULL;
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT'
       OR NEW.value_expression IS DISTINCT FROM OLD.value_expression
       OR NEW.check_function IS DISTINCT FROM OLD.check_function THEN
        NEW.rule_since := statement_timestamp();
    END IF;
    IF TG_OP = 'UPDATE' AND (NEW.value_expression IS DISTINCT FROM OLD.value_expression
                             OR NEW.check_function IS DISTINCT FROM OLD.check_function) THEN
        v_rule_sql := admin.external_ident_rule_sql(NEW, 'ei.ident');
        EXECUTE format($count$
            SELECT count(*) AS n, min(ei.ident) AS example
              FROM public.external_ident AS ei
             WHERE ei.type_id = $1
               AND (%s) IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                                WHERE ex.type_id = ei.type_id AND ex.ident = ei.ident)$count$, v_rule_sql)
            INTO v_failing USING NEW.id;
        IF v_failing.n > 0 THEN
            RAISE EXCEPTION '% stored values of % fail the rule, e.g. %', v_failing.n, NEW.code, v_failing.example
                USING ERRCODE = 'check_violation',
                      HINT = 'Review them with public.external_ident_type_rule_preview and confirm with public.external_ident_type_rule_apply.';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$
```
