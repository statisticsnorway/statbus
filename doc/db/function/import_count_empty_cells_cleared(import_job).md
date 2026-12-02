```sql
CREATE OR REPLACE FUNCTION import.count_empty_cells_cleared(job import_job)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_mode public.import_mode := (job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;
    v_target regclass;
    v_id_column text;
    v_clear_raw text[] := import.columns_whose_empty_cell_clears(job);
    v_parts text;
    v_count integer;
BEGIN
    IF v_mode = 'legal_unit' THEN
        v_target := 'public.legal_unit'; v_id_column := 'legal_unit_id';
    ELSIF v_mode IN ('establishment_formal', 'establishment_informal') THEN
        v_target := 'public.establishment'; v_id_column := 'establishment_id';
    ELSE
        RETURN 0;
    END IF;

    SELECT string_agg(format($$
        SELECT count(*) FROM public.%1$I AS dt
         WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND %3$s
           AND EXISTS (SELECT 1 FROM %4$s AS u
                        WHERE u.id = dt.%2$I AND u.%5$I IS NOT NULL
                          AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */,
            format('dt.%I IS NULL', c.raw) /* %3$s */,
            v_target /* %4$s */, c.col /* %5$I */), ' UNION ALL ')
      INTO v_parts
      -- The unit columns a blank cell may clear, with the raw column that fills each. Name, status and the
      -- unit's links are required or counted apart, so they are not here; legal_form is a legal unit's only.
      FROM (VALUES ('birth_date', 'birth_date_raw'), ('death_date', 'death_date_raw'), ('sector_id', 'sector_code_raw'),
                   ('unit_size_id', 'unit_size_code_raw'), ('legal_form_id', 'legal_form_code_raw'),
                   ('data_source_id', 'data_source_code_raw')) AS c(col, raw)
     WHERE c.raw = ANY (v_clear_raw)
       AND (c.col <> 'legal_form_id' OR v_target = 'public.legal_unit'::regclass);

    v_count := 0;
    IF v_parts IS NOT NULL THEN
        EXECUTE format('SELECT COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_parts) INTO v_count;
    END IF;

    -- dbmsxy 1b: an empty status cell under Empty clears returns the unit to the default status, as an
    -- insert without the column would (owner 2026-12-01 15:25): counted where the unit's stored status
    -- differs from the default during the row's period.
    IF 'status_code_raw' = ANY (v_clear_raw) THEN
        EXECUTE format($$
            SELECT %3$s + count(*)::integer FROM public.%1$I AS dt
             WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND dt.status_code_raw IS NULL
               AND EXISTS (SELECT 1 FROM %4$s AS u
                            WHERE u.id = dt.%2$I AND u.status_id IS DISTINCT FROM public.status_assigned_by_default()
                              AND public.from_until_overlaps(u.valid_from, u.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */, v_count /* %3$s */, v_target /* %4$s */)
        INTO v_count;
    END IF;

    -- dbmsxy: and the stored location values a blank cell clears (import.process_location's second
    -- pass): per location type and clearable column the job clears, a blank in a row where the
    -- unit's location of that type holds a value during the row's period. The country is never cleared.
    SELECT string_agg(format($$
        SELECT count(*) FROM public.%1$I AS dt
         WHERE dt.action = 'use' AND dt.%2$I IS NOT NULL AND dt.%3$I IS NULL
           AND EXISTS (SELECT 1 FROM public.location AS l
                        WHERE l.%2$I = dt.%2$I AND l.type = %4$L::public.location_type AND l.%5$I IS NOT NULL
                          AND public.from_until_overlaps(l.valid_from, l.valid_until, dt.valid_from, dt.valid_until))$$,
            job.data_table_name /* %1$I */, v_id_column /* %2$I */, c.raw /* %3$I */, c.type /* %4$L */, c.col /* %5$I */), ' UNION ALL ')
      INTO v_parts
      FROM (VALUES
              ('physical', 'address_part1', 'physical_address_part1_raw'), ('physical', 'address_part2', 'physical_address_part2_raw'),
              ('physical', 'address_part3', 'physical_address_part3_raw'), ('physical', 'postcode', 'physical_postcode_raw'),
              ('physical', 'postplace', 'physical_postplace_raw'), ('physical', 'region_id', 'physical_region_code_raw'),
              ('physical', 'latitude', 'latitude_raw'), ('physical', 'longitude', 'longitude_raw'), ('physical', 'altitude', 'altitude_raw'),
              ('postal', 'address_part1', 'postal_address_part1_raw'), ('postal', 'address_part2', 'postal_address_part2_raw'),
              ('postal', 'address_part3', 'postal_address_part3_raw'), ('postal', 'postcode', 'postal_postcode_raw'),
              ('postal', 'postplace', 'postal_postplace_raw'), ('postal', 'region_id', 'postal_region_code_raw')
           ) AS c(type, col, raw)
     WHERE c.raw = ANY (v_clear_raw);
    IF v_parts IS NOT NULL THEN
        EXECUTE format('SELECT %s + COALESCE(sum(n), 0)::integer FROM (%s) AS parts(n)', v_count, v_parts) INTO v_count;
    END IF;
    RETURN v_count;
END;
$function$
```
