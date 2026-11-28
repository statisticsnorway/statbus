```sql
CREATE OR REPLACE FUNCTION import.clearable_unit_columns(p_target regclass)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
    SELECT CASE p_target
        WHEN 'public.legal_unit'::regclass THEN jsonb_build_object(
            'birth_date', jsonb_build_array('birth_date_raw'),
            'death_date', jsonb_build_array('death_date_raw'),
            'sector_id', jsonb_build_array('sector_code_raw'),
            'unit_size_id', jsonb_build_array('unit_size_code_raw'),
            'legal_form_id', jsonb_build_array('legal_form_code_raw'),
            'data_source_id', jsonb_build_array('data_source_code_raw'))
        WHEN 'public.establishment'::regclass THEN jsonb_build_object(
            'birth_date', jsonb_build_array('birth_date_raw'),
            'death_date', jsonb_build_array('death_date_raw'),
            'sector_id', jsonb_build_array('sector_code_raw'),
            'unit_size_id', jsonb_build_array('unit_size_code_raw'),
            'data_source_id', jsonb_build_array('data_source_code_raw'))
    END;
$function$
```
