```sql
CREATE OR REPLACE FUNCTION admin.external_ident_exemption_remove_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_refusal text := public.removal_refusal(OLD);
BEGIN
    IF v_refusal IS NOT NULL THEN
        RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'restrict_violation';
    END IF;
    RETURN OLD;
END;
$function$
```
