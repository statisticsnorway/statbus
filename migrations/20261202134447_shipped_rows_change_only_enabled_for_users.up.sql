BEGIN;

CREATE FUNCTION admin.shipped_row_guard() RETURNS trigger
LANGUAGE plpgsql AS $shipped_row_guard$
DECLARE
    -- Columns a user may change on a shipped row: enabled, updated_at, and the
    -- columns this table names as trigger arguments (state the system derives).
    allowed_columns text[] := ARRAY['enabled', 'updated_at'] || TG_ARGV;
    changed_columns text[];
BEGIN
    -- A writer bypassing row-level security (postgres: migrations, the worker,
    -- SECURITY DEFINER functions owned by postgres) maintains what StatBus ships.
    IF NOT row_security_active(TG_RELID) THEN
        IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NOT NEW.custom THEN
            RAISE EXCEPTION '%: a new row must be custom (custom = true); only StatBus ships rows with custom = false', TG_TABLE_NAME
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_OP = 'DELETE' THEN
        IF NOT OLD.custom THEN
            RAISE EXCEPTION '% row % is shipped with StatBus and cannot be deleted; disable it (enabled = false) instead', TG_TABLE_NAME, OLD.id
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
        RAISE EXCEPTION '% row % is shipped with StatBus: only enabled can change, not %', TG_TABLE_NAME, OLD.id, array_to_string(changed_columns, ', ')
            USING ERRCODE = 'insufficient_privilege',
                  HINT = 'Disable the shipped row and add a custom row instead.';
    END IF;
    RETURN NEW;
END;
$shipped_row_guard$;

COMMENT ON FUNCTION admin.shipped_row_guard() IS
'Keeps the rows StatBus ships (custom = false) as shipped, so migrations can find and change them by what was shipped. A user writing under row-level security may only switch enabled on a shipped row, may not insert a row with custom = false, and may not delete a shipped row; customisation is a custom row next to a disabled shipped one. Writers that bypass row-level security (migrations, the worker and SECURITY DEFINER functions owned by postgres) pass. Generated columns and updated_at are not compared; trigger arguments name further columns the system derives (e.g. import_definition.valid).';

CREATE FUNCTION admin.shipped_import_definition_part_guard() RETURNS trigger
LANGUAGE plpgsql AS $shipped_import_definition_part_guard$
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
        RAISE EXCEPTION '% belongs to import_definition % shipped with StatBus: its steps, source columns and mappings cannot change; copy it to a custom definition instead', TG_TABLE_NAME, shipped_id
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$shipped_import_definition_part_guard$;

COMMENT ON FUNCTION admin.shipped_import_definition_part_guard() IS
'The steps, source columns and mappings of a shipped import_definition (custom = false) are part of what StatBus ships, as admin.shipped_row_guard keeps the definition row itself: a user writing under row-level security cannot add, change or remove them. Writers that bypass row-level security pass, so migrations and the lifecycle callbacks that synchronise shipped definitions with external_ident_type and stat_definition keep them current.';

-- code and parent_id follow from path (public.lookup_parent_and_derive_code, which fires first):
-- a custom override of a code re-parents the shipped children onto it.
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.activity_category FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard('code', 'parent_id');
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.sector FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.legal_form FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.status FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.unit_size FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.region_version FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.country FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.foreign_participation FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.legal_rel_type FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.legal_reorg_type FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.power_group_type FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.person_role FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.tag FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.data_source FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard();
-- valid and validation_error are written by admin.validate_import_definition, which runs as the
-- user when they change an import_data_column or import_step; they report, they are not shipped.
CREATE TRIGGER shipped_row_guard BEFORE INSERT OR UPDATE OR DELETE ON public.import_definition FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard('valid', 'validation_error');

CREATE TRIGGER shipped_import_definition_part_guard BEFORE INSERT OR UPDATE OR DELETE ON public.import_definition_step FOR EACH ROW EXECUTE FUNCTION admin.shipped_import_definition_part_guard();
CREATE TRIGGER shipped_import_definition_part_guard BEFORE INSERT OR UPDATE OR DELETE ON public.import_source_column FOR EACH ROW EXECUTE FUNCTION admin.shipped_import_definition_part_guard();
CREATE TRIGGER shipped_import_definition_part_guard BEFORE INSERT OR UPDATE OR DELETE ON public.import_mapping FOR EACH ROW EXECUTE FUNCTION admin.shipped_import_definition_part_guard();

END;
