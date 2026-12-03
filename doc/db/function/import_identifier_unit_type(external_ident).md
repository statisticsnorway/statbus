```sql
CREATE OR REPLACE FUNCTION import.identifier_unit_type(ei external_ident)
 RETURNS statistical_unit_type
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit'
                WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power_group'
           END::public.statistical_unit_type;
$function$
```
