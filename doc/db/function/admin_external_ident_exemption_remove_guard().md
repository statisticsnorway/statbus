```sql
CREATE OR REPLACE FUNCTION admin.external_ident_exemption_remove_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_holder record;
BEGIN
    SELECT t.* INTO v_type FROM public.external_ident_type AS t WHERE t.id = OLD.type_id;
    -- The type itself is being deleted (the exemption goes by ON DELETE CASCADE): nothing to keep.
    IF v_type.id IS NULL OR public.external_ident_value_error(v_type, OLD.ident) IS NULL THEN
        RETURN OLD;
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
     WHERE ei.type_id = OLD.type_id AND ei.ident = OLD.ident
     ORDER BY ei.id
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION '% % is still stored on %: correct the value there first',
            v_type.name, OLD.ident,
            v_holder.unit_kind || ' ' || v_holder.unit_id || COALESCE(' (' || v_holder.unit_name || ')', '')
            USING ERRCODE = 'restrict_violation';
    END IF;
    RETURN OLD;
END;
$function$
```
