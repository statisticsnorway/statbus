```sql
CREATE OR REPLACE FUNCTION import.identifier_unit_id(ei external_ident)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT COALESCE(ei.legal_unit_id, ei.establishment_id, ei.enterprise_id, ei.power_group_id);
$function$
```
