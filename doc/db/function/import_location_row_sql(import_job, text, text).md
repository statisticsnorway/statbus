```sql
CREATE OR REPLACE FUNCTION import.location_row_sql(p_job import_job, p_step_code text, p_row text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_prefix text := CASE p_step_code WHEN 'physical_location' THEN 'physical' WHEN 'postal_location' THEN 'postal' END;
    -- The unit id columns of the job's mode: a generic_unit row names its legal unit or its
    -- establishment (import.analyse_external_idents sets the one its identifiers found).
    v_units text[] := CASE p_job.definition_snapshot->'import_definition'->>'mode'
                       WHEN 'legal_unit' THEN ARRAY['legal_unit_id']
                       WHEN 'generic_unit' THEN ARRAY['legal_unit_id', 'establishment_id']
                       ELSE ARRAY['establishment_id'] END;
    v_listed text[] := import.listed_raw_columns(p_job);
    v_clears boolean := p_job.empty_cells = 'upsert';
    v_columns jsonb;
    v_region text;
    v_country text;
    v_gives text;
    v_unlisted text;
    v_region_given text;
    v_country_given text;
    v_stored text;
    v_removes text;
    v_takes_part text;
BEGIN
    IF v_prefix IS NULL THEN
        RAISE EXCEPTION 'import.location_row_sql: invalid step %', p_step_code;
    END IF;
    v_region := v_prefix || '_region_code_raw';
    v_country := v_prefix || '_country_iso_2_raw';
    -- Each column of the location but its country, with the raw column that fills it.
    v_columns := jsonb_build_object(
        'address_part1', v_prefix || '_address_part1_raw',
        'address_part2', v_prefix || '_address_part2_raw',
        'address_part3', v_prefix || '_address_part3_raw',
        'postcode', v_prefix || '_postcode_raw',
        'postplace', v_prefix || '_postplace_raw',
        'region_id', v_region)
        || CASE WHEN v_prefix = 'physical' THEN jsonb_build_object(
        'latitude', 'latitude_raw', 'longitude', 'longitude_raw', 'altitude', 'altitude_raw') ELSE '{}'::jsonb END;

    -- A region or country the row states: a code that names one. An unknown code states nothing: under
    -- Empty keeps it is a warning and the stored value stays, under Empty clears analysis refuses the row
    -- (import.analyse_location).
    v_region_given := CASE WHEN v_region = ANY (v_listed) THEN format(
        'EXISTS (SELECT 1 FROM public.region AS r WHERE r.code = %1$s.%2$I AND r.version_id = (SELECT st.region_version_id FROM public.settings AS st LIMIT 1))',
        p_row, v_region) ELSE 'false' END;
    v_country_given := CASE WHEN v_country = ANY (v_listed) THEN format(
        'EXISTS (SELECT 1 FROM public.country AS c WHERE c.iso_2 = %1$s.%2$I)', p_row, v_country) ELSE 'false' END;
    -- The row gives the location a value in a column of the file, its region and country included.
    SELECT string_agg(CASE r.raw WHEN v_region THEN v_region_given WHEN v_country THEN v_country_given
                                 ELSE format('NULLIF(%s.%I, '''') IS NOT NULL', p_row, r.raw) END, ' OR ' ORDER BY r.raw)
      INTO v_gives
      FROM (SELECT c.value #>> '{}' AS raw FROM jsonb_each(v_columns) AS c UNION ALL SELECT v_country) AS r
     WHERE r.raw = ANY (v_listed);
    -- A file with no column of this location leaves it alone.
    IF v_gives IS NULL THEN
        RETURN jsonb_build_object('stored', NULL, 'takes_part', 'false', 'removes', 'false',
                                  'country_emptied', 'false', 'region_abroad', 'false');
    END IF;
    -- The stored columns the file does not give, which stay whatever the row says.
    SELECT string_agg(format('l.%I', c.key), ', ' ORDER BY c.key)
      INTO v_unlisted
      FROM jsonb_each(v_columns) AS c
     WHERE NOT (c.value #>> '{}') = ANY (v_listed);

    -- The unit's stored location of this type over the row's period, found by the unit's own column (either, for a
    -- generic_unit row) and IS NULL on the other, which the partial indexes (type, legal_unit_id) and (type, establishment_id)
    -- answer: whether it overlaps the period, is abroad anywhere in it, and keeps a value in a column the
    -- file does not give. A stretch the merge adds where none is stored takes its country from the row,
    -- its region, or the location.country_id default, the domestic country (tgy816).
    v_stored := format($stored$(
        SELECT min(l.id) AS id,
               count(*) > 0 AS overlaps,
               COALESCE(bool_or(l.country_id <> (SELECT st.country_id FROM public.settings AS st LIMIT 1)), false) AS abroad,
               %4$s AS keeps_values
          FROM public.location AS l
         WHERE l.type = %2$L::public.location_type
           AND (%3$s)
           AND l.valid_range && daterange(%1$s.valid_from, %1$s.valid_until))$stored$,
        p_row /* %1$s */, v_prefix /* %2$L */,
        (SELECT string_agg(format('l.%1$I = %2$s.%1$I AND l.%3$I IS NULL', u, p_row,
                                  CASE u WHEN 'legal_unit_id' THEN 'establishment_id' ELSE 'legal_unit_id' END), ' OR ')
           FROM unnest(v_units) AS u) /* %3$s */,
        CASE WHEN v_unlisted IS NULL THEN 'false'
             ELSE format('COALESCE(bool_or(num_nonnulls(%s) > 0), false)', v_unlisted) END /* %4$s */);

    -- Under Empty clears, a row that leaves every column of the stored location empty, its country
    -- included, removes the location for its period (owner 2026-12-01 10:11, 2026-12-02 09:34).
    v_removes := CASE WHEN v_clears AND v_country = ANY (v_listed)
                      THEN format('s.overlaps AND NOT (%s) AND NOT s.keeps_values', v_gives)
                      ELSE 'false' END;
    -- The row is merged: it gives a value, or, under Empty clears, its empty cells clear the stored location.
    v_takes_part := format('((%s)%s) AND NOT (%s)', v_gives,
                           CASE WHEN v_clears THEN ' OR s.overlaps' ELSE '' END, v_removes);

    RETURN jsonb_build_object(
        'stored', v_stored,
        'takes_part', v_takes_part,
        'removes', v_removes,
        -- Under Empty clears an empty country cell, with no region to follow and values left.
        'country_emptied', CASE WHEN v_clears AND v_country = ANY (v_listed)
                                THEN format('(%s) AND s.overlaps AND NOT (%s) AND NOT (%s)', v_takes_part, v_region_given, v_country_given)
                                ELSE 'false' END,
        -- A region for a location stored abroad, with no country to say it moves home: the country is
        -- not in the file, or its empty cell keeps the stored one (Empty keeps).
        'region_abroad', CASE WHEN v_clears AND v_country = ANY (v_listed) THEN 'false'
                              ELSE format('(%s) AND NOT (%s) AND s.abroad', v_region_given, v_country_given) END);
END;
$function$
```
