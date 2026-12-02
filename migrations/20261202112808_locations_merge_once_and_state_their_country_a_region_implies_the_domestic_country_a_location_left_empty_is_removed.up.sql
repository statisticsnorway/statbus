-- dbmsxy 1b, locations (owner 2026-12-02 09:34): import.process_location merges each location once in
-- the job's answer to empty cells, as the units do, with only the file's columns; there is no country
-- default. A row states its country by its country code, or by a region, which implies the domestic
-- country. import.location_row_sql is the one definition of what a row asks of its unit's stored
-- location, read by import.analyse_location (which refuses a row that breaks a rule, naming the
-- columns) and by import.process_location (which merges or removes by it).
BEGIN;

CREATE FUNCTION admin.location_country_from_region()
RETURNS trigger
LANGUAGE plpgsql
AS $location_country_from_region$
BEGIN
    NEW.country_id := (SELECT s.country_id FROM public.settings AS s LIMIT 1);
    RETURN NEW;
END;
$location_country_from_region$;

COMMENT ON FUNCTION admin.location_country_from_region() IS
'A location with a region and no country takes the installation''s country (public.settings.country_id): regions are domestic, so the region states the country. Not a default: a location with neither stays refused by country_id NOT NULL. It lets an import whose file has a region column but no country column add a stretch of location in one merge (import.process_location).';

CREATE TRIGGER location_country_from_region
BEFORE INSERT OR UPDATE ON public.location
FOR EACH ROW WHEN (NEW.country_id IS NULL AND NEW.region_id IS NOT NULL)
EXECUTE FUNCTION admin.location_country_from_region();

CREATE FUNCTION import.location_row_sql(p_job public.import_job, p_step_code text, p_row text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
AS $location_row_sql$
DECLARE
    v_prefix text := CASE p_step_code WHEN 'physical_location' THEN 'physical' WHEN 'postal_location' THEN 'postal' END;
    v_unit text := CASE p_job.definition_snapshot->'import_definition'->>'mode'
                       WHEN 'legal_unit' THEN 'legal_unit_id' ELSE 'establishment_id' END;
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
                                  'needs_country', 'false', 'country_emptied', 'false', 'region_abroad', 'false');
    END IF;
    -- The stored columns the file does not give, which stay whatever the row says.
    SELECT string_agg(format('l.%I', c.key), ', ' ORDER BY c.key)
      INTO v_unlisted
      FROM jsonb_each(v_columns) AS c
     WHERE NOT (c.value #>> '{}') = ANY (v_listed);

    -- The unit's stored location of this type over the row's period, found by the unit's own column and
    -- IS NULL on the other, which the partial indexes (type, legal_unit_id) and (type, establishment_id)
    -- answer: whether it overlaps the period, covers all of it, is abroad anywhere in it, and keeps a value
    -- in a column the file does not give.
    v_stored := format($stored$(
        SELECT min(l.id) AS id,
               count(*) > 0 AS overlaps,
               COALESCE(range_agg(l.valid_range) @> daterange(%1$s.valid_from, %1$s.valid_until), false) AS covers,
               COALESCE(bool_or(l.country_id <> (SELECT st.country_id FROM public.settings AS st LIMIT 1)), false) AS abroad,
               %5$s AS keeps_values
          FROM public.location AS l
         WHERE l.type = %2$L::public.location_type
           AND l.%3$I = %1$s.%3$I AND l.%4$I IS NULL
           AND l.valid_range && daterange(%1$s.valid_from, %1$s.valid_until))$stored$,
        p_row /* %1$s */, v_prefix /* %2$L */, v_unit /* %3$I */,
        CASE v_unit WHEN 'legal_unit_id' THEN 'establishment_id' ELSE 'legal_unit_id' END /* %4$I */,
        CASE WHEN v_unlisted IS NULL THEN 'false'
             ELSE format('COALESCE(bool_or(num_nonnulls(%s) > 0), false)', v_unlisted) END /* %5$s */);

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
        -- The merge would add a stretch the unit has no location for, and the row states no country:
        -- neither its country nor a region, which implies the domestic country.
        'needs_country', format('(%s) AND NOT s.covers AND NOT (%s) AND NOT (%s)', v_takes_part, v_region_given, v_country_given),
        -- Under Empty clears an empty country cell, with no region to follow and values left.
        'country_emptied', CASE WHEN v_clears AND v_country = ANY (v_listed)
                                THEN format('(%s) AND s.overlaps AND NOT (%s) AND NOT (%s)', v_takes_part, v_region_given, v_country_given)
                                ELSE 'false' END,
        -- A region for a location stored abroad, with no country to say it moves home: the country is
        -- not in the file, or its empty cell keeps the stored one (Empty keeps).
        'region_abroad', CASE WHEN v_clears AND v_country = ANY (v_listed) THEN 'false'
                              ELSE format('(%s) AND NOT (%s) AND s.abroad', v_region_given, v_country_given) END);
END;
$location_row_sql$;

COMMENT ON FUNCTION import.location_row_sql(public.import_job, text, text) IS
'What a data row of an import job asks of its unit''s stored location of one type (p_step_code physical_location or postal_location), as SQL over the data row p_row and the stored location s (key stored, a subquery to join as s). The one definition import.analyse_location and import.process_location share (dbmsxy 1b, owner 2026-12-02 09:34): takes_part, the row is merged; removes, under Empty clears the row leaves every column of the location empty, its country included, and removes the location for its period; needs_country, the merge would add a stretch and the row states no country nor a region (a region implies the domestic country; there is no country default); country_emptied, under Empty clears an empty country cell with no region while values remain; region_abroad, a region for a location stored abroad without a country.';

CREATE OR REPLACE PROCEDURE import.analyse_location(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    v_sql TEXT;
    v_error_json_expr_sql TEXT; -- For dt.error (fatal) - though this step makes them non-fatal
    v_warnings_json_expr_sql TEXT; -- For dt.warnings (non-fatal)
    v_error_keys_to_clear_arr TEXT[];
    v_warning_keys_to_clear_arr TEXT[];
    v_skipped_update_count INT;
    error_message TEXT;
    v_error_condition_sql TEXT; -- For non-fatal warnings
    v_fatal_error_condition_sql TEXT; -- For fatal errors like missing country
    v_fatal_error_json_expr_sql TEXT; -- For fatal error messages
    v_address_present_condition_sql TEXT; -- To check if any address part is present
    v_default_country_id INT; -- Default country from settings for region validation
    -- The country a row states: its country code, else the domestic country its region implies; never
    -- a default (owner 2026-12-02 09:34). Defined once (branch-agnostic), as each call writes both
    -- physical_country_id and postal_country_id.
    v_physical_country_id_expr TEXT;
    v_postal_country_id_expr TEXT;

    -- For coordinate validation
    v_coord_cast_error_json_expr_sql TEXT;
    v_coord_range_error_json_expr_sql TEXT;
    v_postal_coord_present_error_json_expr_sql TEXT := $$'{}'::jsonb$$; -- Default to SQL literal for empty JSONB
    v_coord_invalid_value_json_expr_sql TEXT;
    v_any_coord_error_condition_sql TEXT;
    -- The unit id column of the job's mode, to find the unit's stored location.
    v_unit_id_column TEXT;
    -- What a row asks of the unit's stored location of this step's type (import.location_row_sql).
    v_rule jsonb;
    v_prefix TEXT;
    -- The refusals of the location rules, as SQL over the data row and its lookups.
    v_location_rule_sql TEXT;
    v_location_rule_json_sql TEXT;
    -- An unknown region or country code in a column this job clears (Empty clears) refuses the row.
    v_unknown_cleared_code_sql TEXT;
    v_unknown_cleared_code_json_sql TEXT;
BEGIN
    RAISE DEBUG '[Job %] analyse_location (Batch) for step_code %: Starting analysis for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Load default country from settings for region validation - FAIL FAST if not configured.
    -- This is the foundation for both region-context checks and country defaulting (below).
    SELECT country_id INTO v_default_country_id FROM public.settings LIMIT 1;
    IF v_default_country_id IS NULL THEN
        RAISE EXCEPTION '[Job %] analyse_location: No country_id configured in settings table. System must be configured with a default country before processing location data. Run getting-started setup first.', p_job_id;
    END IF;

    -- Validate that the country_id actually exists in the country table
    IF NOT EXISTS (SELECT 1 FROM public.country WHERE id = v_default_country_id) THEN
        RAISE EXCEPTION '[Job %] analyse_location: Invalid country_id % in settings table. Country does not exist in country table.', p_job_id, v_default_country_id;
    END IF;

    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;

    -- Find the step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] analyse_location: Step with code % not found in snapshot.', p_job_id, p_step_code;
    END IF;

    RAISE DEBUG '[Job %] analyse_location: Processing for target % (code: %, priority %)', p_job_id, v_step.name, v_step.code, v_step.priority;

    -- Branch-agnostic defaulting expressions for the UPDATE clause. Both branches write
    -- both physical_country_id and postal_country_id (legacy of the unified UPDATE), so
    -- defaulting must reference each column's OWN address-present condition independently.
    v_physical_country_id_expr := format($$
        CASE WHEN l.resolved_physical_country_id IS NULL AND l.resolved_physical_region_id IS NOT NULL
             THEN %1$L::INTEGER
             ELSE l.resolved_physical_country_id
        END
    $$, v_default_country_id);
    v_postal_country_id_expr := format($$
        CASE WHEN l.resolved_postal_country_id IS NULL AND l.resolved_postal_region_id IS NOT NULL
             THEN %1$L::INTEGER
             ELSE l.resolved_postal_country_id
        END
    $$, v_default_country_id);

    IF p_step_code = 'physical_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'physical_region_code_raw',
            'physical_country_iso_2_raw',
            'latitude_raw', -- Error key for latitude issues
            'longitude_raw', -- Error key for longitude issues
            'altitude_raw' -- Error key for altitude issues
        ];
        v_warning_keys_to_clear_arr := ARRAY['physical_region_code_raw', 'physical_country_iso_2_raw', 'latitude_raw', 'longitude_raw', 'altitude_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.physical_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.physical_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.physical_postcode_raw, '') IS NOT NULL OR NULLIF(dt.physical_postplace_raw, '') IS NOT NULL OR NULLIF(dt.physical_region_code_raw, '') IS NOT NULL)
        $$;
        -- Fatal conditions (mutually exclusive on a single row):
        --   (a) Country code supplied + invalid + address present → unprincipled, can't store.
        --   (b) Region supplied + country resolved as foreign → unprincipled (region is domestic-only).
        --   The location rules (import.location_row_sql) are added for both types below.
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
            OR
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'physical_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.physical_country_iso_2_raw, '') IS NOT NULL AND l.resolved_physical_country_id IS NULL)
                     THEN 'Country is required and must be valid when other physical address details are provided.'
                     ELSE NULL END,
                'physical_region_code_raw',
                CASE WHEN (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_country_id IS NOT NULL AND l.resolved_physical_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL) OR
            -- Missing region warnings for domestic countries: either resolved-as-domestic
            -- or country-defaulted-to-domestic (source NULL + address present). The warning
            -- lives on the field that is actually missing — the region. Country defaulting
            -- itself is silent (regions exist only in the domestic country, so when a region
            -- is supplied the country is implied; when neither is supplied the country
            -- defaults silently and the missing-region warning surfaces below).
            (dt.physical_region_code_raw IS NULL AND (
                (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
            )) OR
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL AND NOT (%2$s)) OR
            (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR
            (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR
            (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL)
        $$, v_default_country_id, v_address_present_condition_sql);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.physical_region_code_raw IS NOT NULL AND l.resolved_physical_region_id IS NULL THEN jsonb_build_object('physical_region_code_raw', dt.physical_region_code_raw)  -- Invalid region code
                WHEN dt.physical_region_code_raw IS NULL AND (
                       (l.resolved_physical_country_id IS NOT DISTINCT FROM %1$L AND l.resolved_physical_country_id IS NOT NULL)
                       OR (NULLIF(dt.physical_country_iso_2_raw, '') IS NULL AND %2$s)
                     ) THEN jsonb_build_object('physical_region_code_raw', NULL)  -- Missing region for domestic country (resolved or defaulted)
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country_defaulted warning. The warning about absence lives on the
            -- region above — that's the actually-missing data. Country defaulting is silent
            -- because the region (when supplied) implies the country.
            CASE WHEN dt.physical_country_iso_2_raw IS NOT NULL AND l.resolved_physical_country_id IS NULL THEN jsonb_build_object('physical_country_iso_2_raw', dt.physical_country_iso_2_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL THEN jsonb_build_object('latitude_raw', dt.latitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL THEN jsonb_build_object('longitude_raw', dt.longitude_raw) ELSE '{}'::jsonb END ||
            CASE WHEN dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL THEN jsonb_build_object('altitude_raw', dt.altitude_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql);

        -- Coordinate error expressions for physical location
        v_coord_cast_error_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', l.latitude_error_msg) ||
                jsonb_build_object('longitude_raw', l.longitude_error_msg) ||
                jsonb_build_object('altitude_raw', l.altitude_error_msg)
            )
        $$;
        v_coord_range_error_json_expr_sql := $jsonb_expr$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90) THEN format($$Value %1$s out of range. Expected -90 to 90.$$, l.resolved_typed_latitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180) THEN format($$Value %1$s out of range. Expected -180 to 180.$$, l.resolved_typed_longitude::TEXT /* %1$s */) ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0 THEN format($$Value %1$s cannot be negative. Expected >= 0.$$, l.resolved_typed_altitude::TEXT /* %1$s */) ELSE NULL END)
            )
        $jsonb_expr$;
        v_coord_invalid_value_json_expr_sql := $$
            jsonb_strip_nulls(
                jsonb_build_object('latitude_raw', CASE WHEN (dt.latitude_raw IS NOT NULL AND l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) THEN dt.latitude_raw ELSE NULL END) ||
                jsonb_build_object('longitude_raw', CASE WHEN (dt.longitude_raw IS NOT NULL AND l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) THEN dt.longitude_raw ELSE NULL END) ||
                jsonb_build_object('altitude_raw', CASE WHEN (dt.altitude_raw IS NOT NULL AND l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) THEN dt.altitude_raw ELSE NULL END)
            )
        $$;
        v_any_coord_error_condition_sql := $$
            (l.latitude_error_msg IS NOT NULL) OR (l.resolved_typed_latitude IS NOT NULL AND (l.resolved_typed_latitude < -90 OR l.resolved_typed_latitude > 90)) OR
            (l.longitude_error_msg IS NOT NULL) OR (l.resolved_typed_longitude IS NOT NULL AND (l.resolved_typed_longitude < -180 OR l.resolved_typed_longitude > 180)) OR
            (l.altitude_error_msg IS NOT NULL) OR (l.resolved_typed_altitude IS NOT NULL AND l.resolved_typed_altitude < 0) OR
            ((NULLIF(dt.latitude_raw, '') IS NULL) <> (NULLIF(dt.longitude_raw, '') IS NULL))
        $$;
        -- A point is a pair (location's "coordinates require both latitude and longitude"): a row that
        -- gives one of latitude and longitude without the other is refused on the missing one, so it never
        -- reaches the merge, where it would fail the whole batch.
        v_coord_cast_error_json_expr_sql := v_coord_cast_error_json_expr_sql || $$ || jsonb_strip_nulls(jsonb_build_object(
                'latitude_raw', CASE WHEN NULLIF(dt.latitude_raw, '') IS NULL AND NULLIF(dt.longitude_raw, '') IS NOT NULL
                                     THEN 'A longitude needs its latitude: give both, or neither.' END,
                'longitude_raw', CASE WHEN NULLIF(dt.longitude_raw, '') IS NULL AND NULLIF(dt.latitude_raw, '') IS NOT NULL
                                      THEN 'A latitude needs its longitude: give both, or neither.' END))
        $$;

    ELSIF p_step_code = 'postal_location' THEN
        v_error_keys_to_clear_arr := ARRAY[
            'postal_region_code_raw',
            'postal_country_iso_2_raw'
        ];
        v_warning_keys_to_clear_arr := ARRAY['postal_region_code_raw', 'postal_country_iso_2_raw'];
        v_address_present_condition_sql := $$
            (NULLIF(dt.postal_address_part1_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part2_raw, '') IS NOT NULL OR NULLIF(dt.postal_address_part3_raw, '') IS NOT NULL OR
             NULLIF(dt.postal_postcode_raw, '') IS NOT NULL OR NULLIF(dt.postal_postplace_raw, '') IS NOT NULL OR NULLIF(dt.postal_region_code_raw, '') IS NOT NULL)
        $$;
        v_fatal_error_condition_sql := format($$(
            (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
            OR
            (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
        )$$, v_default_country_id, v_address_present_condition_sql);
        v_fatal_error_json_expr_sql := format($$
            jsonb_strip_nulls(jsonb_build_object(
                'postal_country_iso_2_raw',
                CASE WHEN (%2$s AND NULLIF(dt.postal_country_iso_2_raw, '') IS NOT NULL AND l.resolved_postal_country_id IS NULL)
                     THEN 'Country is required and must be valid when other postal address details are provided.'
                     ELSE NULL END,
                'postal_region_code_raw',
                CASE WHEN (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_country_id IS NOT NULL AND l.resolved_postal_country_id IS DISTINCT FROM %1$L)
                     THEN 'Region can only be supplied for the domestic country.'
                     ELSE NULL END
            ))
        $$, v_default_country_id, v_address_present_condition_sql);
        v_error_condition_sql := format($$
            -- Invalid region codes for any country (both domestic and foreign)
            (dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL) OR
            -- NOTE: postal does NOT emit a domestic-NULL-region warning. Region is not required
            -- for postal addresses; absence is a principled state, not missing data.
            -- NOTE: postal does NOT emit a country-defaulted warning either. For a postal address,
            -- "no country" naturally means "domestic" — the default IS the principled valid state,
            -- not missingness. With country defaulting silent (per unified principle) and no
            -- domestic-NULL-region warning, postal stays fully silent for region/country handling.
            -- Invalid country code without address (no-address case, otherwise fatal handles it).
            (dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL AND NOT (%2$s))
        $$, v_default_country_id, v_address_present_condition_sql);

        v_warnings_json_expr_sql := format($$
            CASE
                WHEN dt.postal_region_code_raw IS NOT NULL AND l.resolved_postal_region_id IS NULL THEN jsonb_build_object('postal_region_code_raw', dt.postal_region_code_raw)  -- Invalid region code
                -- NOTE: no domestic-NULL-region warning for postal; absence is principled.
                ELSE '{}'::jsonb
            END ||
            -- NOTE: no country-defaulted warning emission for postal either. The WRITE still
            -- defaults to settings.country_id via v_postal_country_id_expr; the defaulting
            -- is silent because absent-country-on-postal IS the principled valid state.
            CASE WHEN dt.postal_country_iso_2_raw IS NOT NULL AND l.resolved_postal_country_id IS NULL THEN jsonb_build_object('postal_country_iso_2_raw', dt.postal_country_iso_2_raw) ELSE '{}'::jsonb END
        $$, v_default_country_id, v_address_present_condition_sql);

        -- A postal address carries no position (public.location's
        -- postal_locations_cannot_have_coordinates): the postal step takes no
        -- coordinate columns, so it has no coordinate errors.
        v_coord_cast_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_range_error_json_expr_sql := $$'{}'::jsonb$$;
        v_coord_invalid_value_json_expr_sql := $$'{}'::jsonb$$;
        v_any_coord_error_condition_sql := $$false$$;

    ELSE
        RAISE EXCEPTION '[Job %] analyse_location: Invalid p_step_code provided: %. Expected ''physical_location'' or ''postal_location''.', p_job_id, p_step_code;
    END IF;

    -- dbmsxy 1b, the location rules (owner 2026-12-02 09:34), as import.process_location applies them:
    -- a row that would add a stretch of location must state its country, by its country code or a
    -- region (a region implies the domestic country; there is no default); under Empty clears the
    -- country can't be emptied while other values stay; a region for a location stored abroad needs
    -- the country too. Each refuses the row, naming the columns.
    v_prefix := replace(p_step_code, '_location', '');
    v_rule := import.location_row_sql(v_job, p_step_code, 'bd');
    v_location_rule_sql := '(l.needs_country OR l.country_emptied OR l.region_abroad)';
    v_location_rule_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(%1$L,
        CASE WHEN l.needs_country THEN %2$L
             WHEN l.country_emptied THEN %3$L
             WHEN l.region_abroad THEN %4$L END))$$,
        v_prefix || '_country_iso_2_raw' /* %1$L */,
        format('This row adds a %1$s location for a period the unit has none, which needs its country: give %1$s_country_iso_2 or %1$s_region_code.', v_prefix) /* %2$L */,
        format('The country can''t be emptied: give %1$s_country_iso_2 or %1$s_region_code, or empty every column of the %1$s location to remove it.', v_prefix) /* %3$L */,
        format('The %1$s location is stored in another country: give %1$s_country_iso_2 with the region.', v_prefix) /* %4$L */);
    v_fatal_error_condition_sql := format('(%s OR %s)', v_fatal_error_condition_sql, v_location_rule_sql);
    -- The specific refusals above (an unknown country, a region abroad) name the cell to fix, so they win
    -- over the rule's message on the same column.
    v_fatal_error_json_expr_sql := format('(CASE WHEN %2$s THEN %3$s ELSE ''{}''::jsonb END || %1$s)',
                                          v_fatal_error_json_expr_sql, v_location_rule_sql, v_location_rule_json_sql);

    -- dbmsxy 1b: an unknown region or country code under Empty clears refuses the row (owner
    -- 2026-12-01 22:02): the merge would clear the stored region or country because of a typo. Under
    -- Empty keeps it is a warning (v_error_condition_sql). The columns a job clears are
    -- import.empty_cell_clear_columns.
    v_unknown_cleared_code_sql := format($$(
        (%1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL)
        OR (%2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL)
    )$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id');
    v_unknown_cleared_code_json_sql := format($$jsonb_strip_nulls(jsonb_build_object(
        %3$L, CASE WHEN %1$L::boolean AND NULLIF(dt.%3$I, '') IS NOT NULL AND l.%5$I IS NULL
                   THEN 'The region ''' || dt.%3$I || ''' is not a region in use. Fix the code, or leave the cell empty to clear the stored region (this job clears what a cell leaves empty, "Empty clears").' END,
        %4$L, CASE WHEN %2$L::boolean AND NULLIF(dt.%4$I, '') IS NOT NULL AND l.%6$I IS NULL
                   THEN 'The country ''' || dt.%4$I || ''' is not a country in use. Fix the code, or leave the cell empty to clear the stored country (this job clears what a cell leaves empty, "Empty clears").' END))$$,
        replace(p_step_code, '_location', '') || '_region_code_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_country_iso_2_raw' = ANY (import.empty_cell_clear_columns(v_job)),
        replace(p_step_code, '_location', '') || '_region_code_raw',
        replace(p_step_code, '_location', '') || '_country_iso_2_raw',
        'resolved_' || replace(p_step_code, '_location', '') || '_region_id',
        'resolved_' || replace(p_step_code, '_location', '') || '_country_id');

    -- Step 1: Materialize the batch data into a temp table for performance.
    -- The unit id of the job's mode finds the unit's stored location (import.location_row_sql).
    v_unit_id_column := CASE (v_job.definition_snapshot->'import_definition'->>'mode')
        WHEN 'legal_unit' THEN 'legal_unit_id' ELSE 'establishment_id' END;
    IF to_regclass('pg_temp.t_batch_data') IS NOT NULL THEN DROP TABLE t_batch_data; END IF;
    v_sql := format($$
        CREATE TEMP TABLE t_batch_data ON COMMIT DROP AS
        SELECT
            dt.row_id,
            dt.physical_region_code_raw, dt.physical_country_iso_2_raw,
            dt.postal_region_code_raw, dt.postal_country_iso_2_raw,
            dt.latitude_raw, dt.longitude_raw, dt.altitude_raw,
            dt.%3$I_address_part1_raw, dt.%3$I_address_part2_raw, dt.%3$I_address_part3_raw,
            dt.%3$I_postcode_raw, dt.%3$I_postplace_raw,
            dt.valid_from, dt.valid_until, dt.%2$I
        FROM %1$I dt
        WHERE dt.batch_seq = $1
          AND dt.action IS DISTINCT FROM 'skip';
    $$, v_data_table_name /* %1$I */, v_unit_id_column /* %2$I */, v_prefix /* %3$I */);
    EXECUTE v_sql USING p_batch_seq;

    ANALYZE t_batch_data;

    -- Step 2: Resolve all distinct codes and numerics from the batch in separate temp tables.
    IF to_regclass('pg_temp.t_resolved_codes') IS NOT NULL THEN DROP TABLE t_resolved_codes; END IF;
    CREATE TEMP TABLE t_resolved_codes ON COMMIT DROP AS
    WITH distinct_codes AS (
        SELECT physical_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(physical_region_code_raw, '') IS NOT NULL
        UNION SELECT physical_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(physical_country_iso_2_raw, '') IS NOT NULL
        UNION SELECT postal_region_code_raw AS code, 'region' AS type FROM t_batch_data WHERE NULLIF(postal_region_code_raw, '') IS NOT NULL
        UNION SELECT postal_country_iso_2_raw AS code, 'country' AS type FROM t_batch_data WHERE NULLIF(postal_country_iso_2_raw, '') IS NOT NULL
    )
    SELECT dc.code, dc.type, COALESCE(r.id, c.id) as resolved_id
    FROM distinct_codes dc
    LEFT JOIN public.region r ON dc.type = 'region' AND dc.code = r.code
    LEFT JOIN public.country c ON dc.type = 'country' AND dc.code = c.iso_2;

    IF to_regclass('pg_temp.t_resolved_numerics') IS NOT NULL THEN DROP TABLE t_resolved_numerics; END IF;
    CREATE TEMP TABLE t_resolved_numerics ON COMMIT DROP AS
    WITH distinct_numerics AS (
        SELECT latitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(latitude_raw, '') IS NOT NULL
        UNION SELECT longitude_raw AS num_string, 'NUMERIC(9,6)' AS num_type FROM t_batch_data WHERE NULLIF(longitude_raw, '') IS NOT NULL
        UNION SELECT altitude_raw AS num_string, 'NUMERIC(6,1)' AS num_type FROM t_batch_data WHERE NULLIF(altitude_raw, '') IS NOT NULL
    )
    SELECT
        dn.num_string, dn.num_type,
        cast_result.p_value, cast_result.p_error_message
    FROM distinct_numerics dn
    LEFT JOIN LATERAL import.try_cast_to_numeric_specific(dn.num_string, dn.num_type) AS cast_result ON TRUE;

    ANALYZE t_resolved_codes;
    ANALYZE t_resolved_numerics;

    v_sql := format($SQL$
        WITH
        lookups AS (
            SELECT
                bd.row_id AS data_row_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.physical_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1)) as resolved_physical_region_id,
                phys_c.resolved_id as resolved_physical_country_id,
                -- Enhanced region resolution: always look for region by code, but validate context later
                (SELECT r.id FROM public.region r WHERE r.code = bd.postal_region_code_raw AND r.version_id = (SELECT region_version_id FROM public.settings LIMIT 1)) as resolved_postal_region_id,
                post_c.resolved_id as resolved_postal_country_id,
                phys_lat.p_value as resolved_typed_latitude,
                phys_lat.p_error_message as latitude_error_msg,
                phys_lon.p_value as resolved_typed_longitude,
                phys_lon.p_error_message as longitude_error_msg,
                phys_alt.p_value as resolved_typed_altitude,
                phys_alt.p_error_message as altitude_error_msg,
                -- The location rules over the unit's stored location of this type (import.location_row_sql).
                (%20$s) AS needs_country,
                (%21$s) AS country_emptied,
                (%22$s) AS region_abroad
            FROM t_batch_data bd
            LEFT JOIN LATERAL %23$s AS s ON true
            LEFT JOIN t_resolved_codes phys_c ON bd.physical_country_iso_2_raw = phys_c.code AND phys_c.type = 'country'
            LEFT JOIN t_resolved_codes post_c ON bd.postal_country_iso_2_raw = post_c.code AND post_c.type = 'country'
            LEFT JOIN t_resolved_numerics phys_lat ON bd.latitude_raw = phys_lat.num_string AND phys_lat.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_lon ON bd.longitude_raw = phys_lon.num_string AND phys_lon.num_type = 'NUMERIC(9,6)'
            LEFT JOIN t_resolved_numerics phys_alt ON bd.altitude_raw = phys_alt.num_string AND phys_alt.num_type = 'NUMERIC(6,1)'
        )
        UPDATE public.%1$I dt SET
            physical_address_part1 = NULLIF(dt.physical_address_part1_raw, ''),
            physical_address_part2 = NULLIF(dt.physical_address_part2_raw, ''),
            physical_address_part3 = NULLIF(dt.physical_address_part3_raw, ''),
            physical_postcode = NULLIF(dt.physical_postcode_raw, ''),
            physical_postplace = NULLIF(dt.physical_postplace_raw, ''),
            physical_region_id = l.resolved_physical_region_id,
            physical_country_id = %15$s,
            latitude = l.resolved_typed_latitude,
            longitude = l.resolved_typed_longitude,
            altitude = l.resolved_typed_altitude,
            postal_address_part1 = NULLIF(dt.postal_address_part1_raw, ''),
            postal_address_part2 = NULLIF(dt.postal_address_part2_raw, ''),
            postal_address_part3 = NULLIF(dt.postal_address_part3_raw, ''),
            postal_postcode = NULLIF(dt.postal_postcode_raw, ''),
            postal_postplace = NULLIF(dt.postal_postplace_raw, ''),
            postal_region_id = l.resolved_postal_region_id,
            postal_country_id = %16$s,
            action = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'skip'::public.import_row_action_type -- Fatal error: set action to skip
                        ELSE dt.action -- Preserve existing action otherwise
                     END,
            state = CASE
                        WHEN (%6$s) OR (%10$s) OR (%18$s) THEN 'error'::public.import_data_state -- Fatal country error, any coordinate error, or an unknown code the job would clear
                        ELSE 'analysing'::public.import_data_state
                    END,
            errors = jsonb_strip_nulls(
                        (dt.errors - %3$L::text[]) -- Start with existing errors, clearing old ones for this step
                        || CASE WHEN (%6$s) THEN (%7$s) ELSE '{}'::jsonb END -- Add Fatal country/region error message
                        || (%11$s) -- Add Coordinate cast error messages
                        || (%12$s) -- Add Coordinate range error messages
                        || (%13$s) -- Add Postal coordinate present error message
                        || (%19$s) -- An unknown region or country code the job would clear
                    ),
            warnings = (
                        (dt.warnings - %8$L::text[]) -- Start with existing warnings, clearing old ones for this step
                        || CASE WHEN (%4$s) AND NOT ((%6$s) OR (%10$s) OR (%18$s)) THEN (%5$s) ELSE '{}'::jsonb END -- Add Non-fatal region/country codes (if no fatal/coord error)
                        || CASE WHEN (%10$s) THEN jsonb_strip_nulls(%14$s) ELSE '{}'::jsonb END -- Add Original invalid coordinate values (strip nulls here)
                    ),
            last_completed_priority = %9$L::INTEGER -- Always v_step.priority
        FROM lookups l
        WHERE dt.row_id = l.data_row_id;
    $SQL$,
        v_data_table_name,                          /* %1$I (target table) */
        v_default_country_id,                       /* %2$L (default country for region resolution) */
        v_error_keys_to_clear_arr,                  /* %3$L (for clearing error keys) */
        v_error_condition_sql,                      /* %4$s (non-fatal region/country error condition) */
        v_warnings_json_expr_sql,                   /* %5$s (for adding non-fatal region/country warnings) */
        v_fatal_error_condition_sql,                /* %6$s (fatal country/region error condition) */
        v_fatal_error_json_expr_sql,                /* %7$s (for adding fatal country/region error message) */
        v_warning_keys_to_clear_arr,                /* %8$L (for clearing warnings keys) */
        v_step.priority,                            /* %9$L (for last_completed_priority) */
        v_any_coord_error_condition_sql,            /* %10$s (any coordinate error condition) */
        v_coord_cast_error_json_expr_sql,           /* %11$s (coordinate cast error JSON) */
        v_coord_range_error_json_expr_sql,          /* %12$s (coordinate range error JSON) */
        v_postal_coord_present_error_json_expr_sql, /* %13$s (postal has coords error JSON) */
        v_coord_invalid_value_json_expr_sql,        /* %14$s (original invalid coordinate values JSON) */
        v_physical_country_id_expr,                 /* %15$s (physical_country_id with default fallback) */
        v_postal_country_id_expr,                   /* %16$s (postal_country_id with default fallback) */
        v_unit_id_column,                           /* %17$I (the unit id column of the job's mode) */
        v_unknown_cleared_code_sql,                 /* %18$s (an unknown code in a column the job clears) */
        v_unknown_cleared_code_json_sql,            /* %19$s (the error naming it) */
        v_rule->>'needs_country',                   /* %20$s (a new stretch without a country) */
        v_rule->>'country_emptied',                 /* %21$s (an emptied country, values left) */
        v_rule->>'region_abroad',                   /* %22$s (a region for a location stored abroad) */
        COALESCE(v_rule->>'stored', '(SELECT NULL::integer AS id)') /* %23$s (the unit's stored location) */
    );

    RAISE DEBUG '[Job %] analyse_location: Single-pass batch update for non-skipped rows for step %: %', p_job_id, p_step_code, v_sql;

    BEGIN
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Updated % non-skipped rows in single pass for step %.', p_job_id, v_update_count, p_step_code;

        -- Unconditionally advance priority for all rows in batch to ensure progress
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.batch_seq = $1 AND dt.last_completed_priority < %2$L;
        $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Unconditionally advancing priority for all batch rows with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_location: Advanced last_completed_priority for % total rows in batch for step %.', p_job_id, v_skipped_update_count, p_step_code;

        v_sql := format($$SELECT COUNT(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.state = 'error' AND (dt.errors ?| %2$L::text[])$$,
                       v_data_table_name /* %1$I */, v_error_keys_to_clear_arr /* %2$L */);
        RAISE DEBUG '[Job %] analyse_location: Counting errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql
        INTO v_error_count
        USING p_batch_seq;
        RAISE DEBUG '[Job %] analyse_location: Estimated errors in this step for batch: %', p_job_id, v_error_count;

    EXCEPTION
        WHEN PROGRAM_LIMIT_EXCEEDED THEN -- e.g. statement too complex, or other similar limit errors
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Program limit exceeded during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Fallback or simplified error marking might be needed here if the main query is too complex
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($$Program limit error for step %1$s: %2$s$$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            -- Don't re-throw - job is marked as failed
        WHEN OTHERS THEN
            error_message := SQLERRM;
            RAISE WARNING '[Job %] analyse_location: Unexpected error during single-pass batch update for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
            -- Attempt to mark individual data rows as error (best effort)
            BEGIN
                v_sql := format($$
                    UPDATE public.%1$I dt SET
                        state = %2$L,
                        errors = dt.errors || jsonb_build_object('location_batch_error', 'Unexpected error during update for step %3$s: ' || %4$L),
                        last_completed_priority = dt.last_completed_priority -- Do not advance priority on unexpected error, use existing LCP
                    WHERE dt.batch_seq = $1;
                $$, v_data_table_name /* %1$I */, 'error'::public.import_data_state /* %2$L */, p_step_code /* %3$s */, error_message /* %4$L */);
                RAISE DEBUG '[Job %] analyse_location: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
                EXECUTE v_sql USING p_batch_seq;
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING '[Job %] analyse_location: Could not mark individual data rows as error after unexpected error: %', p_job_id, SQLERRM;
            END;
            -- Mark the job as failed
            UPDATE public.import_job
            SET error = jsonb_build_object('analyse_location_error', format($SQL$Unexpected error for step %1$s: %2$s$SQL$, p_step_code /* %1$s */, error_message /* %2$s */))::TEXT,
                state = 'failed'
            WHERE id = p_job_id;
            RAISE DEBUG '[Job %] analyse_location: Marked job as failed due to unexpected error for step %: %', p_job_id, p_step_code, error_message;
            -- Don't re-throw - job is marked as failed
    END;

    -- Propagate errors to all rows of a new entity if one fails (best-effort)
    BEGIN
        CALL import.propagate_fatal_error_to_entity_batch(p_job_id, v_data_table_name, p_batch_seq, v_error_keys_to_clear_arr, p_step_code);
    EXCEPTION WHEN OTHERS THEN
        RAISE WARNING '[Job %] analyse_location: Non-fatal error during error propagation: %', p_job_id, SQLERRM;
    END;

    RAISE DEBUG '[Job %] analyse_location (Batch): Finished analysis for batch for step %. Errors newly marked in this step: %', p_job_id, p_step_code, v_error_count;
END;
$procedure$
;

CREATE OR REPLACE PROCEDURE import.process_location(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_definition public.import_definition;
    v_step public.import_step;
    v_data_table_name TEXT;
    v_sql TEXT;
    v_error_count INT := 0;
    v_update_count INT := 0;
    error_message TEXT;
    v_job_mode public.import_mode;
    v_select_lu_id_expr TEXT;
    v_select_est_id_expr TEXT;
    v_source_view_name TEXT;
    v_relevant_rows_count INT;
    v_merge_mode sql_saga.temporal_merge_mode;
    -- dbmsxy: the *_raw columns the job gives values for (import.listed_raw_columns), and per payload
    -- column of this location type the raw column that fills it.
    v_listed text[];
    v_prefix text;
    v_columns jsonb;
    v_payload text;
    -- What a row asks of the unit's stored location (import.location_row_sql).
    v_rule jsonb;
    -- Per row of the batch, whether it is merged or removes the location; one table per step, as the
    -- step's source view reads it.
    v_rows_table_name text;
    v_any_removes boolean;
BEGIN
    RAISE DEBUG '[Job %] process_location (Batch) for step_code %: Starting operation for batch_seq %', p_job_id, p_step_code, p_batch_seq;

    -- Get job details
    SELECT * INTO v_job FROM public.import_job ij WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    SELECT * INTO v_definition FROM jsonb_populate_record(NULL::public.import_definition, v_job.definition_snapshot->'import_definition');
    IF v_definition IS NULL THEN RAISE EXCEPTION '[Job %] Failed to load import_definition from snapshot', p_job_id; END IF;

    -- Get step details
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = p_step_code;
    IF NOT FOUND THEN RAISE EXCEPTION '[Job %] process_location: Step with code % not found in snapshot.', p_job_id, p_step_code; END IF;

    v_job_mode := v_definition.mode;

    -- Select the correct parent unit ID column based on job mode, or NULL if not applicable.
    IF v_job_mode = 'legal_unit' THEN
        v_select_lu_id_expr := 'dt.legal_unit_id';
        v_select_est_id_expr := 'NULL::INTEGER';
    ELSIF v_job_mode = 'establishment_formal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSIF v_job_mode = 'establishment_informal' THEN
        v_select_lu_id_expr := 'NULL::INTEGER';
        v_select_est_id_expr := 'dt.establishment_id';
    ELSE
        RAISE EXCEPTION '[Job %] process_location: Unhandled job mode % for unit ID selection.', p_job_id, v_job_mode;
    END IF;

    -- dbmsxy 1b: one merge per batch in the job's answer to empty cells, as for units
    -- (import.process_legal_unit). The source carries only the columns the file gives, so a column it
    -- does not give is untouched in both modes, a country included: a file without a country column
    -- never changes a stored country, and a new stretch takes the domestic country from its region
    -- (admin.location_country_from_region). The rows that take part, and those that remove the
    -- location, are what import.location_row_sql says, the definition analysis refused rows by.
    IF p_step_code NOT IN ('physical_location', 'postal_location') THEN
        RAISE EXCEPTION '[Job %] process_location: Invalid step_code %.', p_job_id, p_step_code;
    END IF;
    v_source_view_name := 'temp_loc_source_view_' || p_step_code;
    v_rows_table_name := 'temp_loc_rows_' || p_step_code;
    v_prefix := CASE p_step_code WHEN 'physical_location' THEN 'physical' ELSE 'postal' END;
    v_listed := import.listed_raw_columns(v_job);
    v_rule := import.location_row_sql(v_job, p_step_code, 'dt');
    -- Each payload column of the location: the data-table column with its analysed value, and the
    -- raw data-table column that fills it.
    v_columns := jsonb_build_object(
        'address_part1', jsonb_build_array(v_prefix || '_address_part1', v_prefix || '_address_part1_raw'),
        'address_part2', jsonb_build_array(v_prefix || '_address_part2', v_prefix || '_address_part2_raw'),
        'address_part3', jsonb_build_array(v_prefix || '_address_part3', v_prefix || '_address_part3_raw'),
        'postcode', jsonb_build_array(v_prefix || '_postcode', v_prefix || '_postcode_raw'),
        'postplace', jsonb_build_array(v_prefix || '_postplace', v_prefix || '_postplace_raw'),
        'region_id', jsonb_build_array(v_prefix || '_region_id', v_prefix || '_region_code_raw'),
        'country_id', jsonb_build_array(v_prefix || '_country_id', v_prefix || '_country_iso_2_raw'),
        'data_source_id', jsonb_build_array('data_source_id', 'data_source_code_raw'))
        || CASE WHEN p_step_code = 'physical_location' THEN jsonb_build_object(
        'latitude', jsonb_build_array('latitude', 'latitude_raw'),
        'longitude', jsonb_build_array('longitude', 'longitude_raw'),
        'altitude', jsonb_build_array('altitude', 'altitude_raw')) ELSE '{}'::jsonb END;
    -- The file's columns, with the region's version beside its region (location_region_version_consistency:
    -- a location has both or neither).
    SELECT string_agg(format('dt.%I AS %I', c.value->>0, c.key)
                      || CASE WHEN c.key = 'region_id'
                              THEN format(', (SELECT r.version_id FROM public.region AS r WHERE r.id = dt.%I) AS region_version_id', c.value->>0)
                              ELSE '' END, ', ' ORDER BY c.key)
      INTO v_payload
      FROM jsonb_each(v_columns) AS c
     WHERE (c.value->>1) = ANY (v_listed);
    IF v_payload IS NULL OR v_rule->>'stored' IS NULL THEN
        RAISE DEBUG '[Job %] process_location: The file has no column of step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    -- Per row of the batch: whether it is merged or removes the location. A source view left by an earlier
    -- job in this transaction goes first: its columns are that job's file, which a replace cannot drop.
    IF to_regclass('pg_temp.' || quote_ident(v_source_view_name)) IS NOT NULL THEN
        EXECUTE format('DROP VIEW pg_temp.%I', v_source_view_name);
    END IF;
    IF to_regclass('pg_temp.' || quote_ident(v_rows_table_name)) IS NOT NULL THEN
        EXECUTE format('DROP TABLE pg_temp.%I', v_rows_table_name);
    END IF;
    EXECUTE format($$
        CREATE TEMP TABLE %6$I ON COMMIT DROP AS
        SELECT dt.row_id, s.id AS stored_id, dt.valid_from, dt.valid_until,
               dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
               (%3$s) AS takes_part, (%4$s) AS removes
          FROM public.%1$I AS dt
          CROSS JOIN LATERAL %5$s AS s
         WHERE dt.batch_seq = %2$L AND dt.action = 'use';
    $$, v_data_table_name /* %1$I */, p_batch_seq /* %2$L */, v_rule->>'takes_part' /* %3$s */,
        v_rule->>'removes' /* %4$s */, v_rule->>'stored' /* %5$s */, v_rows_table_name /* %6$I */);

    -- An updatable view over the data table, so the merge writes its identity and feedback back. It
    -- reads the same rule as the rows table, not the table itself, so each stays free to be dropped.
    v_sql := format($$
        CREATE OR REPLACE TEMP VIEW %1$I AS
        SELECT
            dt.row_id,
            dt.founding_row_id,
            dt.%6$I AS id,
            %2$s AS legal_unit_id,
            %3$s AS establishment_id,
            %7$L::public.location_type AS type,
            dt.valid_from,
            dt.valid_to,
            dt.valid_until,
            %8$s,
            dt.edit_by_user_id, dt.edit_at, dt.edit_comment,
            dt.errors, dt.merge_status
        FROM public.%4$I dt
        WHERE dt.batch_seq = %5$L
          AND dt.action = 'use'
          AND EXISTS (SELECT 1 FROM %9$s AS s WHERE %10$s);
    $$,
        v_source_view_name,           /* %1$I */
        v_select_lu_id_expr,          /* %2$s */
        v_select_est_id_expr,         /* %3$s */
        v_data_table_name,            /* %4$I */
        p_batch_seq,                  /* %5$L */
        v_prefix || '_location_id',   /* %6$I */
        v_prefix,                     /* %7$L */
        v_payload,                    /* %8$s */
        v_rule->>'stored',            /* %9$s */
        v_rule->>'takes_part'         /* %10$s */
    );

    RAISE DEBUG '[Job %] process_location: Creating temp source view %s with SQL: %', p_job_id, v_source_view_name, v_sql;
    EXECUTE v_sql;

    v_sql := format('SELECT count(*) FROM %I', v_source_view_name);
    RAISE DEBUG '[Job %] process_location: Counting relevant rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_relevant_rows_count;
    -- Rows outside the merge may still remove the location (below).
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM pg_temp.%I WHERE removes)', v_rows_table_name) INTO v_any_removes;
    IF v_relevant_rows_count = 0 AND NOT v_any_removes THEN
        RAISE DEBUG '[Job %] process_location: No usable location data in this batch for step %. Skipping.', p_job_id, p_step_code;
        RETURN;
    END IF;

    RAISE DEBUG '[Job %] process_location: Calling sql_saga.temporal_merge for % rows (step: %).', p_job_id, v_relevant_rows_count, p_step_code;

    BEGIN
        -- The job's answer to empty cells (public.import_job.empty_cells): patch ("Empty keeps") keeps
        -- what an empty cell leaves NULL, upsert ("Empty clears") clears it. Every strategy merges the
        -- entity: the strategy gates the unit (import.analyse_external_idents skips a row whose unit
        -- does not exist), and a location is a piece of an existing unit, inserted or updated.
        v_merge_mode := CASE v_job.empty_cells
            WHEN 'upsert' THEN 'MERGE_ENTITY_UPSERT'::sql_saga.temporal_merge_mode
            ELSE 'MERGE_ENTITY_PATCH'::sql_saga.temporal_merge_mode
        END;
        RAISE DEBUG '[Job %] process_location: Merge mode % from empty cells %', p_job_id, v_merge_mode, v_job.empty_cells;

        IF v_relevant_rows_count > 0 THEN
        CALL sql_saga.temporal_merge(
            target_table => 'public.location'::regclass,
            source_table => v_source_view_name::regclass,
            primary_identity_columns => ARRAY['id'],
            natural_identity_columns => ARRAY['legal_unit_id', 'establishment_id', 'type'],
            mode => v_merge_mode,
            row_id_column => 'row_id',
            founding_id_column => 'founding_row_id',
            update_source_with_identity => true,
            update_source_with_feedback => true,
            feedback_status_column => 'merge_status',
            feedback_status_key => p_step_code,
            feedback_error_column => 'errors',
            feedback_error_key => p_step_code
        );
        END IF;

        -- A row that leaves every column of the stored location empty under Empty clears removes the
        -- location for the row's period: a location of no values is no location (owner 2026-12-01
        -- 10:11, 2026-12-02 09:34).
        IF v_any_removes THEN
            IF to_regclass('pg_temp.temp_loc_remove_source') IS NOT NULL THEN DROP TABLE temp_loc_remove_source; END IF;
            EXECUTE format($$
                CREATE TEMP TABLE temp_loc_remove_source ON COMMIT DROP AS
                SELECT r.row_id, r.stored_id AS id, r.valid_from, r.valid_until, r.edit_by_user_id, r.edit_at, r.edit_comment
                  FROM pg_temp.%I AS r WHERE r.removes;
            $$, v_rows_table_name);
            CALL sql_saga.temporal_merge(
                target_table => 'public.location'::regclass,
                source_table => 'temp_loc_remove_source'::regclass,
                primary_identity_columns => ARRAY['id'],
                mode => 'DELETE_FOR_PORTION_OF',
                row_id_column => 'row_id'
            );
            EXECUTE format($$
                UPDATE public.%1$I AS dt
                   SET errors = dt.errors || jsonb_build_object(%2$L, f.error_message),
                       state = 'error'::public.import_data_state
                  FROM pg_temp.temporal_merge_feedback AS f
                 WHERE f.status = 'ERROR' AND dt.row_id = f.source_row_id;
            $$, v_data_table_name /* %1$I */, p_step_code /* %2$L */);
        END IF;

        v_sql := format($$ SELECT count(*) FROM public.%1$I dt WHERE dt.batch_seq = $1 AND dt.errors->%2$L IS NOT NULL $$,
            v_data_table_name, /* %1$I */
            p_step_code        /* %2$L */
        );
        RAISE DEBUG '[Job %] process_location: Counting merge errors with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql INTO v_error_count USING p_batch_seq;

        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = (CASE WHEN dt.errors ? %3$L THEN 'error' ELSE 'processing' END)::public.import_data_state
            FROM %2$I v
            WHERE dt.row_id = v.row_id;
        $$,
            v_data_table_name,  /* %1$I */
            v_source_view_name, /* %2$I */
            p_step_code         /* %3$L */
        );
        RAISE DEBUG '[Job %] process_location: Updating state post-merge with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_update_count = ROW_COUNT;
        v_update_count := v_update_count - v_error_count;

        RAISE DEBUG '[Job %] process_location: Merge finished for step %. Success: %, Errors: %', p_job_id, p_step_code, v_update_count, v_error_count;

    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS error_message = MESSAGE_TEXT;
        RAISE WARNING '[Job %] process_location: Error during temporal_merge for step %: %. SQLSTATE: %', p_job_id, p_step_code, error_message, SQLSTATE;
        v_sql := format($$UPDATE public.%1$I dt SET state = 'error'::public.import_data_state, errors = errors || jsonb_build_object('batch_error_process_location', %2$L) WHERE dt.batch_seq = $1$$,
                        v_data_table_name, /* %1$I */
                        error_message      /* %2$L */
        );
        RAISE DEBUG '[Job %] process_location: Marking rows as error in exception handler with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql USING p_batch_seq;
        RAISE; -- Re-throw
    END;

    RAISE DEBUG '[Job %] process_location (Batch): Finished for step %. Total Processed: %, Errors: %',
        p_job_id, p_step_code, v_update_count + v_error_count, v_error_count;
END;
$procedure$
;

END;
