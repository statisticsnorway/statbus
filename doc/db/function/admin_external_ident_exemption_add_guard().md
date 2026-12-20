```sql
CREATE OR REPLACE FUNCTION admin.external_ident_exemption_add_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_type public.external_ident_type;
BEGIN
    IF btrim(COALESCE(NEW.reason, '')) = '' THEN
        RAISE EXCEPTION 'A reason is required' USING ERRCODE = 'check_violation';
    END IF;
    IF EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                WHERE ex.type_id = NEW.type_id AND ex.ident = NEW.ident) THEN
        RAISE EXCEPTION '% is already exempt', NEW.ident USING ERRCODE = 'unique_violation';
    END IF;
    IF current_setting('statbus.exempting_for_new_rule', true) = 'on' THEN
        RETURN NEW;
    END IF;
    SELECT t.* INTO v_type FROM public.external_ident_type AS t WHERE t.id = NEW.type_id;
    IF admin.external_ident_rule_error(v_type, NEW.ident) IS NULL THEN
        RAISE EXCEPTION 'Passes the rule; no exemption needed' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$function$
```
