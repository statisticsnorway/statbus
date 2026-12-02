```sql
CREATE OR REPLACE FUNCTION admin.external_ident_type_rule_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_failing record;
BEGIN
    NEW.value_expression := NULLIF(NEW.value_expression, '');
    NEW.rule_message := NULLIF(NEW.rule_message, '');
    PERFORM admin.external_ident_type_check_expression(NEW.value_expression);
    IF NEW.value_expression IS NULL THEN
        NEW.rule_since := NULL;
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT' OR NEW.value_expression IS DISTINCT FROM OLD.value_expression THEN
        NEW.rule_since := statement_timestamp();
    END IF;
    IF TG_OP = 'UPDATE' AND NEW.value_expression IS DISTINCT FROM OLD.value_expression THEN
        SELECT count(*) AS n, min(ei.ident) AS example INTO v_failing
          FROM public.external_ident AS ei
         WHERE ei.type_id = NEW.id
           AND public.external_ident_value_error(NEW, ei.ident) IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                            WHERE ex.type_id = ei.type_id AND ex.ident = ei.ident);
        IF v_failing.n > 0 THEN
            RAISE EXCEPTION '% stored values of % fail the rule %, e.g. %', v_failing.n, NEW.code, NEW.value_expression, v_failing.example
                USING ERRCODE = 'check_violation',
                      HINT = 'Review them with public.external_ident_type_rule_preview and confirm with public.external_ident_type_rule_apply.';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$
```
