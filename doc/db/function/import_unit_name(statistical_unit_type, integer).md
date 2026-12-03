```sql
CREATE OR REPLACE FUNCTION import.unit_name(unit_type statistical_unit_type, unit_id integer)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$
    SELECT CASE unit_name.unit_type
        WHEN 'legal_unit' THEN (SELECT lu.name FROM public.legal_unit AS lu WHERE lu.id = unit_name.unit_id ORDER BY lu.valid_from DESC LIMIT 1)
        WHEN 'establishment' THEN (SELECT es.name FROM public.establishment AS es WHERE es.id = unit_name.unit_id ORDER BY es.valid_from DESC LIMIT 1)
        WHEN 'enterprise' THEN (SELECT en.short_name FROM public.enterprise AS en WHERE en.id = unit_name.unit_id)
        WHEN 'power_group' THEN (SELECT pg.name FROM public.power_group AS pg WHERE pg.id = unit_name.unit_id)
    END;
$function$
```
