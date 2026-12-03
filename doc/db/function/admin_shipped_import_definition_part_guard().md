```sql
CREATE OR REPLACE FUNCTION admin.shipped_import_definition_part_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    definition_ids integer[];
    shipped_id integer;
BEGIN
    IF NOT row_security_active(TG_RELID) THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;
    definition_ids := CASE TG_OP
        WHEN 'INSERT' THEN ARRAY[NEW.definition_id]
        WHEN 'DELETE' THEN ARRAY[OLD.definition_id]
        ELSE ARRAY[OLD.definition_id, NEW.definition_id] END;
    SELECT d.id INTO shipped_id
      FROM public.import_definition AS d
     WHERE d.id = ANY(definition_ids) AND NOT d.custom
     LIMIT 1;
    IF FOUND THEN
        RAISE EXCEPTION '% belongs to import_definition %, a system row (custom = false): its steps, source columns and mappings cannot change; copy it to a custom definition instead', TG_TABLE_NAME, shipped_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$function$
```
