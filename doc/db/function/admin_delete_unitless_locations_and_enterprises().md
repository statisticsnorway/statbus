```sql
CREATE OR REPLACE PROCEDURE admin.delete_unitless_locations_and_enterprises()
 LANGUAGE plpgsql
AS $procedure$
BEGIN
    DELETE FROM public.location AS l
     WHERE l.legal_unit_id IS NULL AND l.establishment_id IS NULL;
    DELETE FROM public.enterprise AS en
     WHERE NOT EXISTS (SELECT 1 FROM public.legal_unit AS lu WHERE lu.enterprise_id = en.id)
       AND NOT EXISTS (SELECT 1 FROM public.establishment AS es WHERE es.enterprise_id = en.id);
END;
$procedure$
```
