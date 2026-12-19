```sql
CREATE OR REPLACE FUNCTION public.removal_refusal(exemption external_ident_exemption)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_holder record;
BEGIN
    SELECT t.* INTO v_type FROM public.external_ident_type AS t WHERE t.id = exemption.type_id;
    IF v_type.id IS NULL OR public.external_ident_value_error(v_type, exemption.ident) IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal unit'
                WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power group'
                ELSE 'person' END AS unit_kind,
           COALESCE(ei.legal_unit_id, ei.establishment_id, ei.enterprise_id, ei.power_group_id, ei.person_id) AS unit_id,
           COALESCE((SELECT lu.name FROM public.legal_unit AS lu WHERE lu.id = ei.legal_unit_id
                      ORDER BY lu.valid_from DESC LIMIT 1),
                    (SELECT es.name FROM public.establishment AS es WHERE es.id = ei.establishment_id
                      ORDER BY es.valid_from DESC LIMIT 1)) AS unit_name
      INTO v_holder
      FROM public.external_ident AS ei
     WHERE ei.type_id = exemption.type_id AND ei.ident = exemption.ident
     ORDER BY ei.id
     LIMIT 1;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    RETURN format('%s %s is still stored on %s: correct the value there first',
        v_type.name, exemption.ident,
        v_holder.unit_kind || ' ' || v_holder.unit_id || COALESCE(' (' || v_holder.unit_name || ')', ''));
END;
$function$
```
