```sql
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
$function$
```
