-- Migration 20261203105600: guard messages say system row (1j6hhw)
--
-- The vocabulary for code-list rows is custom / system (system = custom false).
-- Only the message texts and comments of the two guards change.

BEGIN;

CREATE OR REPLACE FUNCTION admin.shipped_row_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    -- Columns a user may change on a system row: enabled, updated_at, and the
    -- columns this table names as trigger arguments (state the system derives).
    allowed_columns text[] := ARRAY['enabled', 'updated_at'] || TG_ARGV;
    changed_columns text[];
BEGIN
    -- A writer bypassing row-level security (postgres: migrations, the worker,
    -- SECURITY DEFINER functions owned by postgres) maintains the system rows.
    IF NOT row_security_active(TG_RELID) THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NOT NEW.custom THEN
            RAISE EXCEPTION '%: a new row must be custom (custom = true); only StatBus ships system rows (custom = false)', TG_TABLE_NAME
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF NOT OLD.custom THEN
            RAISE EXCEPTION '% row % is a system row (custom = false) and cannot be deleted; disable it (enabled = false) instead', TG_TABLE_NAME, OLD.id
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        RETURN OLD;
    END IF;

    -- UPDATE
    IF OLD.custom THEN
        RETURN NEW;
    END IF;
    -- Generated columns (e.g. labels, levels) follow from the others.
    allowed_columns := allowed_columns || ARRAY(
        SELECT a.attname::text FROM pg_catalog.pg_attribute AS a
         WHERE a.attrelid = TG_RELID AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated <> '');
    SELECT array_agg(n.key ORDER BY n.key) INTO changed_columns
      FROM jsonb_each(to_jsonb(NEW) - allowed_columns) AS n
     WHERE n.value IS DISTINCT FROM (to_jsonb(OLD) -> n.key);
    IF changed_columns IS NOT NULL THEN
        RAISE EXCEPTION '% row % is a system row (custom = false): only enabled can change, not %', TG_TABLE_NAME, OLD.id, array_to_string(changed_columns, ', ')
            USING ERRCODE = 'insufficient_privilege',
                  HINT = 'Disable the system row and add a custom row instead.';
    END IF;
    RETURN NEW;
END;
$function$;

COMMENT ON FUNCTION admin.shipped_row_guard() IS
'Keeps the system rows (custom = false) as StatBus defines them, so migrations can find and change them. A user writing under row-level security may only switch enabled on a system row, may not insert a row with custom = false, and may not delete a system row; customisation is a custom row (custom = true) next to a disabled system row. Writers that bypass row-level security (migrations, the worker and SECURITY DEFINER functions owned by postgres) pass. Generated columns and updated_at are not compared; trigger arguments name further columns the system derives (e.g. import_definition.valid).';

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
$function$;

COMMENT ON FUNCTION admin.shipped_import_definition_part_guard() IS
'The steps, source columns and mappings of a system import_definition (custom = false) are part of the system row, as admin.shipped_row_guard keeps the definition row itself: a user writing under row-level security cannot add, change or remove them. Writers that bypass row-level security pass, so migrations and the lifecycle callbacks that synchronise system definitions with external_ident_type and stat_definition keep them current.';

END;
