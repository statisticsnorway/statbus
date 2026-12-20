```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_rule_apply(type_code text, value_expression text, rule_message text, check_function text, confirmed_count integer)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_failing_count integer;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    IF v_type.id IS NULL THEN
        RAISE EXCEPTION 'No identifier type with code %', type_code;
    END IF;
    -- No identifier is written between counting the failing values and setting the rule.
    LOCK TABLE public.external_ident IN SHARE ROW EXCLUSIVE MODE;

    CREATE TEMP TABLE external_ident_rule_failing ON COMMIT DROP AS
    SELECT DISTINCT p.ident
      FROM public.external_ident_type_rule_preview(type_code, value_expression, rule_message, check_function) AS p;
    SELECT count(*) INTO v_failing_count FROM external_ident_rule_failing;
    IF v_failing_count IS DISTINCT FROM confirmed_count THEN
        RAISE EXCEPTION '% stored values of % fail the rule, but % were confirmed: review them again',
            v_failing_count, type_code, confirmed_count
            USING ERRCODE = 'serialization_failure';
    END IF;

    -- The values fail the rule being set, not yet the stored one: admin.external_ident_exemption_add_guard
    -- leaves them to the count confirmed above.
    PERFORM set_config('statbus.exempting_for_new_rule', 'on', true);
    INSERT INTO public.external_ident_exemption (type_id, ident, reason)
    SELECT v_type.id, f.ident, format('present before the rule of %s', to_char(current_date, 'YYYY-MM-DD'))
      FROM external_ident_rule_failing AS f;
    PERFORM set_config('statbus.exempting_for_new_rule', 'off', true);
    DROP TABLE external_ident_rule_failing;

    UPDATE public.external_ident_type AS t
       SET value_expression = v_type.value_expression,
           rule_message = v_type.rule_message,
           check_function = v_type.check_function
     WHERE t.id = v_type.id;
    RETURN v_failing_count;
END;
$function$
```
