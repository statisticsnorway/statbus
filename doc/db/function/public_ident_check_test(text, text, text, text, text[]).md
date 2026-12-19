```sql
CREATE OR REPLACE FUNCTION public.ident_check_test(type_code text, value_expression text, rule_message text, check_function text, samples text[])
 RETURNS TABLE(sample text, error text, detail text)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_rule_sql text;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    v_rule_sql := COALESCE(admin.external_ident_rule_sql(v_type, 's.sample'), 'NULL::text');
    RETURN QUERY EXECUTE format(
        'SELECT s.sample, f.error, CASE WHEN f.error IS NOT NULL THEN $2 END
           FROM unnest($1) WITH ORDINALITY AS s(sample, n)
          CROSS JOIN LATERAL (SELECT %s AS error) AS f
          ORDER BY s.n', v_rule_sql)
        USING samples, admin.external_ident_rule_explanation(v_type);
END;
$function$
```
