```sql
CREATE OR REPLACE PROCEDURE import.cleanup_identifier_correction_data_columns()
 LANGUAGE plpgsql
AS $procedure$
BEGIN
    DELETE FROM public.import_data_column AS dc
     USING public.import_step AS s
     WHERE s.id = dc.step_id AND s.code = 'identifier_correction'
       AND dc.purpose = 'source_input'
       AND dc.column_name NOT IN ('failed_row_raw', 'fix_raw', 'unit_type_raw', 'name_raw', 'notes_raw')
       AND NOT EXISTS (SELECT 1 FROM public.external_ident_type_enabled AS eit
                        WHERE eit.shape = 'regular'
                          AND dc.column_name IN (eit.code || '_raw', eit.code || '_existing_raw', eit.code || '_upload_raw'));
END;
$procedure$
```
