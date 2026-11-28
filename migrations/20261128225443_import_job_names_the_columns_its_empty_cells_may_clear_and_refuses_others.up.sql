-- Migration 20261128225443: an import job names the columns its empty cells may clear, and refuses
-- a per-column choice outside them (dbmsxy). Today's behaviour is unchanged: empty_cells defaults to
-- keep, and clear and per_column already cleared exactly these columns (import.clear_empty_cells,
-- import.process_location); this names them for the person choosing and refuses the others.
BEGIN;

-- The raw data-table columns whose empty cell may clear a stored value, with the unit or location
-- column each fills, and the group of columns that are cleared together. One declaration, read by
-- the job's computed column (public.clearable_columns) and its check
-- (admin.import_job_check_clear_columns).
CREATE FUNCTION import.clearable_raw_columns()
RETURNS TABLE (raw_column text, clear_group text)
LANGUAGE sql IMMUTABLE
AS $clearable_raw_columns$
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
$clearable_raw_columns$;
COMMENT ON FUNCTION import.clearable_raw_columns() IS
'The raw data-table columns whose empty cell may clear a stored value (import_job.empty_cells), and the group each is cleared with: latitude, longitude and altitude form the group "coordinates", the others clear alone. A unit''s name, status, identifiers and links, a location''s country, and the values of the contact, activity, statistical variable and tag steps are never cleared by an empty cell, so they are not listed. Read by public.clearable_columns and admin.import_job_check_clear_columns.';

-- The job's source columns whose empty cell may clear a stored value, in definition order.
CREATE FUNCTION public.clearable_columns(job public.import_job)
RETURNS text[]
LANGUAGE sql STABLE
AS $clearable_columns$
    SELECT COALESCE(array_agg(item.source_column->>'column_name' ORDER BY (item.source_column->>'priority')::integer), ARRAY[]::text[])
      FROM jsonb_to_recordset(COALESCE(job.definition_snapshot->'import_mapping_list', '[]'::jsonb))
           AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
      JOIN import.clearable_raw_columns() AS c ON c.raw_column = item.target_data_column->>'column_name'
     WHERE item.target_data_column->>'purpose' = 'source_input'
       AND item.source_column IS NOT NULL;
$clearable_columns$;
COMMENT ON FUNCTION public.clearable_columns(public.import_job) IS
'The source columns of a job whose empty cell may clear a stored value: the columns the upload page offers for empty_cells = per_column (import.clearable_raw_columns). PostgREST computed column: GET /rest/import_job?select=*,clearable_columns.';
GRANT EXECUTE ON FUNCTION public.clearable_columns(public.import_job) TO authenticated, regular_user, admin_user;

-- empty_cells_clear_columns names only clearable columns, and whole groups.
CREATE FUNCTION admin.import_job_check_clear_columns()
RETURNS trigger
LANGUAGE plpgsql
AS $import_job_check_clear_columns$
DECLARE
    v_refused text[];
    v_incomplete text[];
BEGIN
    -- A list with another empty_cells, or outside upload_columns, is refused by the table's own
    -- checks (import_job_empty_cells_clear_columns_with_per_column, ..._are_upload_columns), which
    -- run after this trigger; this checks the per_column choice only.
    IF NEW.empty_cells IS DISTINCT FROM 'per_column' OR NEW.empty_cells_clear_columns IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT array_agg(c ORDER BY c) INTO v_refused
      FROM unnest(NEW.empty_cells_clear_columns) AS c
     WHERE c <> ALL (public.clearable_columns(NEW));
    IF v_refused IS NOT NULL THEN
        RAISE EXCEPTION 'These columns cannot be cleared: %. A unit always keeps its name, status, identifiers and links, and a location its country.', array_to_string(v_refused, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    -- The job's other source columns in a group a ticked column belongs to.
    WITH mapped AS (
        SELECT item.source_column->>'column_name' AS source_column, c.clear_group
          FROM jsonb_to_recordset(COALESCE(NEW.definition_snapshot->'import_mapping_list', '[]'::jsonb))
               AS item(mapping jsonb, source_column jsonb, target_data_column jsonb)
          JOIN import.clearable_raw_columns() AS c ON c.raw_column = item.target_data_column->>'column_name'
         WHERE item.target_data_column->>'purpose' = 'source_input'
           AND item.source_column->>'column_name' = ANY (NEW.upload_columns))
    SELECT array_agg(m.source_column ORDER BY m.source_column) INTO v_incomplete
      FROM mapped AS m
     WHERE m.clear_group IN (SELECT t.clear_group FROM mapped AS t WHERE t.source_column = ANY (NEW.empty_cells_clear_columns))
       AND m.source_column <> ALL (NEW.empty_cells_clear_columns);
    IF v_incomplete IS NOT NULL THEN
        RAISE EXCEPTION 'Tick % as well: coordinates are cleared together.', array_to_string(v_incomplete, ', ')
            USING ERRCODE = 'check_violation';
    END IF;

    RETURN NEW;
END;
$import_job_check_clear_columns$;
COMMENT ON FUNCTION admin.import_job_check_clear_columns() IS
'Refuses empty_cells_clear_columns that name a column outside public.clearable_columns(job), or part of a group cleared together (import.clearable_raw_columns: latitude, longitude and altitude of the file). Names the columns.';

CREATE TRIGGER import_job_check_clear_columns
    BEFORE INSERT OR UPDATE OF empty_cells, empty_cells_clear_columns, upload_columns ON public.import_job
    FOR EACH ROW EXECUTE FUNCTION admin.import_job_check_clear_columns();

END;
