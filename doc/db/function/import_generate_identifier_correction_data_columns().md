```sql
CREATE OR REPLACE PROCEDURE import.generate_identifier_correction_data_columns()
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_step_id integer;
    v_definition public.import_definition;
BEGIN
    SELECT id INTO STRICT v_step_id FROM public.import_step WHERE code = 'identifier_correction';

    -- Per regular identifier type: the new value (<code>), the stored value it replaces (<code>_existing)
    -- and the failed file's value (<code>_upload, to read). Priority from the type's own, after the fixed columns.
    INSERT INTO public.import_data_column (step_id, column_name, column_type, purpose, is_nullable, priority, target_pg_type)
    SELECT v_step_id, eit.code || p.suffix || '_raw', 'TEXT', 'source_input', true, 100 + eit.priority * 3 + p.part, 'character varying(50)'
      FROM public.external_ident_type_enabled AS eit,
           (VALUES (0, '_existing'), (1, '_upload'), (2, '')) AS p(part, suffix)
     WHERE eit.shape = 'regular'
    ON CONFLICT (step_id, column_name) DO UPDATE SET priority = EXCLUDED.priority
     WHERE public.import_data_column.priority IS DISTINCT FROM EXCLUDED.priority;

    -- The definition reads each of them from the file column of the same name. failed_row, name and
    -- <code>_upload are there for the person: the job ignores them.
    SELECT * INTO v_definition FROM public.import_definition WHERE slug = 'identifier_correction';
    IF NOT FOUND OR NOT v_definition.enabled OR v_definition.custom THEN
        RETURN;
    END IF;
    INSERT INTO public.import_source_column (definition_id, column_name, priority)
    SELECT v_definition.id, regexp_replace(dc.column_name, '_raw$', ''), dc.priority
      FROM public.import_data_column AS dc
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
    ON CONFLICT (definition_id, column_name) DO UPDATE SET priority = EXCLUDED.priority
     WHERE public.import_source_column.priority IS DISTINCT FROM EXCLUDED.priority;
    INSERT INTO public.import_mapping (definition_id, source_column_id, target_data_column_id, target_data_column_purpose, is_ignored)
    SELECT v_definition.id, sc.id, dc.id, 'source_input', false
      FROM public.import_data_column AS dc
      JOIN public.import_source_column AS sc
        ON sc.definition_id = v_definition.id AND sc.column_name = regexp_replace(dc.column_name, '_raw$', '')
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
       AND NOT (dc.column_name IN ('failed_row_raw', 'name_raw') OR dc.column_name LIKE '%\_upload\_raw')
    ON CONFLICT (definition_id, source_column_id, target_data_column_id) DO NOTHING;
    INSERT INTO public.import_mapping (definition_id, source_column_id, is_ignored)
    SELECT v_definition.id, sc.id, true
      FROM public.import_data_column AS dc
      JOIN public.import_source_column AS sc
        ON sc.definition_id = v_definition.id AND sc.column_name = regexp_replace(dc.column_name, '_raw$', '')
     WHERE dc.step_id = v_step_id AND dc.purpose = 'source_input'
       AND (dc.column_name IN ('failed_row_raw', 'name_raw') OR dc.column_name LIKE '%\_upload\_raw')
       AND NOT EXISTS (SELECT 1 FROM public.import_mapping AS m WHERE m.definition_id = v_definition.id AND m.source_column_id = sc.id);
    PERFORM admin.validate_import_definition(v_definition.id);
END;
$procedure$
```
