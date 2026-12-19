```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_save(type_id integer, name text, code text, description text, shape external_ident_shape, labels text, priority integer, enabled boolean, rule_changed boolean, value_expression text, rule_message text, check_function text, confirmed_count integer, remove_exemption_ids integer[] DEFAULT '{}'::integer[])
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_code text;
    v_exempted integer := 0;
BEGIN
    SELECT t.code INTO v_code FROM public.external_ident_type AS t WHERE t.id = external_ident_type_save.type_id;
    IF v_code IS NULL THEN
        RAISE EXCEPTION 'No identifier type with id %', external_ident_type_save.type_id;
    END IF;
    IF external_ident_type_save.rule_changed THEN
        v_exempted := public.external_ident_type_rule_apply(
            type_code => v_code,
            value_expression => external_ident_type_save.value_expression,
            rule_message => external_ident_type_save.rule_message,
            check_function => external_ident_type_save.check_function,
            confirmed_count => COALESCE(external_ident_type_save.confirmed_count, 0));
    END IF;
    -- After the rule: a removal is judged against the rule being saved.
    DELETE FROM public.external_ident_exemption AS ex
     WHERE ex.type_id = external_ident_type_save.type_id
       AND ex.id = ANY(COALESCE(external_ident_type_save.remove_exemption_ids, '{}'));
    UPDATE public.external_ident_type AS t
       SET name = external_ident_type_save.name,
           code = external_ident_type_save.code,
           description = external_ident_type_save.description,
           shape = external_ident_type_save.shape,
           labels = NULLIF(external_ident_type_save.labels, '')::public.ltree,
           priority = external_ident_type_save.priority,
           enabled = external_ident_type_save.enabled
     WHERE t.id = external_ident_type_save.type_id;
    RETURN v_exempted;
END;
$function$
```
