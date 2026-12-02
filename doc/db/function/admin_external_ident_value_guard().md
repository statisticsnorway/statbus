```sql
CREATE OR REPLACE FUNCTION admin.external_ident_value_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_failing record;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.external_ident_type WHERE value_expression IS NOT NULL) THEN
        RETURN NULL;
    END IF;
    SELECT n.ident, failure.message INTO v_failing
      FROM written_rows AS n
      JOIN public.external_ident_type AS eit ON eit.id = n.type_id AND eit.value_expression IS NOT NULL
     CROSS JOIN LATERAL (SELECT public.external_ident_value_error(eit, n.ident) AS message) AS failure
     WHERE failure.message IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                        WHERE ex.type_id = n.type_id AND ex.ident = n.ident)
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION '%', v_failing.message
            USING ERRCODE = 'check_violation', DETAIL = format('Value: %s', v_failing.ident);
    END IF;
    RETURN NULL;
END;
$function$
```
