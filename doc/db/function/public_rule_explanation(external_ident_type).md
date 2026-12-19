```sql
CREATE OR REPLACE FUNCTION public.rule_explanation(external_ident_type external_ident_type)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT admin.external_ident_rule_explanation(external_ident_type)
$function$
```
