```sql
CREATE OR REPLACE FUNCTION public.external_ident_type_rule_preview_listed(type_code text, value_expression text, rule_message text DEFAULT NULL::text, check_function text DEFAULT NULL::text, listed integer DEFAULT 50)
 RETURNS TABLE(external_ident_id integer, ident text, unit_type statistical_unit_type, unit_id integer, error text, failing_count integer)
 LANGUAGE sql
 STABLE
AS $function$
    WITH failing AS (
        SELECT p.*, dense_rank() OVER (ORDER BY p.ident) AS value_rank
          FROM public.external_ident_type_rule_preview(type_code, value_expression, rule_message, check_function) AS p
    ), total AS (
        SELECT max(f.value_rank)::integer AS failing_count FROM failing AS f
    )
    SELECT f.external_ident_id, f.ident, f.unit_type, f.unit_id, f.error, total.failing_count
      FROM failing AS f CROSS JOIN total
     WHERE f.value_rank <= listed
     ORDER BY f.ident, f.external_ident_id;
$function$
```
