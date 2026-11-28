```sql
CREATE OR REPLACE FUNCTION import.clearable_raw_columns()
 RETURNS TABLE(raw_column text, clear_group text)
 LANGUAGE sql
 IMMUTABLE
AS $function$
    VALUES
        -- Legal unit and establishment values (import.clearable_unit_columns).
        ('birth_date_raw', 'birth_date_raw'),
        ('death_date_raw', 'death_date_raw'),
        ('sector_code_raw', 'sector_code_raw'),
        ('unit_size_code_raw', 'unit_size_code_raw'),
        ('legal_form_code_raw', 'legal_form_code_raw'),
        ('data_source_code_raw', 'data_source_code_raw'),
        -- Location values (import.process_location's second pass). The country stays.
        ('physical_address_part1_raw', 'physical_address_part1_raw'),
        ('physical_address_part2_raw', 'physical_address_part2_raw'),
        ('physical_address_part3_raw', 'physical_address_part3_raw'),
        ('physical_postcode_raw', 'physical_postcode_raw'),
        ('physical_postplace_raw', 'physical_postplace_raw'),
        ('physical_region_code_raw', 'physical_region_code_raw'),
        ('postal_address_part1_raw', 'postal_address_part1_raw'),
        ('postal_address_part2_raw', 'postal_address_part2_raw'),
        ('postal_address_part3_raw', 'postal_address_part3_raw'),
        ('postal_postcode_raw', 'postal_postcode_raw'),
        ('postal_postplace_raw', 'postal_postplace_raw'),
        ('postal_region_code_raw', 'postal_region_code_raw'),
        -- A location has both latitude and longitude or neither, and altitude only with them
        -- (location's checks), so the three are cleared together.
        ('latitude_raw', 'coordinates'),
        ('longitude_raw', 'coordinates'),
        ('altitude_raw', 'coordinates');
$function$
```
