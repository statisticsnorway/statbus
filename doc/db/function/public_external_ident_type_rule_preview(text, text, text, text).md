```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_rule_preview(type_code text, value_expression text, rule_message text DEFAULT NULL::text, check_function text DEFAULT NULL::text)
 RETURNS TABLE(external_ident_id integer, ident text, unit_type statistical_unit_type, unit_id integer, error text)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_rule_sql text;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    v_rule_sql := admin.external_ident_rule_sql(v_type, 'ei.ident');
    IF v_rule_sql IS NULL OR v_type.id IS NULL THEN
        RETURN;
    END IF;
    RETURN QUERY EXECUTE format($preview$
    SELECT ei.id, ei.ident::text,
           CASE WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power_group'
           END::public.statistical_unit_type,
           COALESCE(ei.establishment_id, ei.legal_unit_id, ei.enterprise_id, ei.power_group_id, ei.person_id),
           failure.message
      FROM public.external_ident AS ei
     CROSS JOIN LATERAL (SELECT %1$s AS message) AS failure
     WHERE ei.type_id = $1
       AND failure.message IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                        WHERE ex.type_id = ei.type_id AND ex.ident = ei.ident)
     ORDER BY ei.ident, ei.id$preview$, v_rule_sql)
    USING v_type.id;
END;
$function$
```
