```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_rule_test(type_code text, value_expression text, rule_message text, samples text[])
 RETURNS TABLE(sample text, error text)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message);
    RETURN QUERY
    SELECT s.sample, public.external_ident_value_error(v_type, s.sample)
      FROM unnest(samples) WITH ORDINALITY AS s(sample, n)
     ORDER BY s.n;
END;
$function$
```
