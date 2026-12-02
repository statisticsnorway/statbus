```sql
CREATE OR REPLACE FUNCTION admin.shipped_rows_edited_become_custom(table_name regclass)
 RETURNS void
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_table text := (SELECT c.relname FROM pg_class AS c WHERE c.oid = table_name);
    v_factory text := v_table || '_factory_default';
    v_columns text;          -- the factory table's columns, e.g. code, name
    v_set_factory text;      -- SET list restoring those columns from fd
    v_t_columns text;        -- the same columns of the table row t
    v_fd_columns text;       -- the same columns of the factory row fd
    v_edited record;
    v_custom_id int;
    v_reference record;
BEGIN
    IF to_regclass('public.' || v_factory) IS NULL THEN
        RAISE EXCEPTION 'admin.shipped_rows_edited_become_custom: % has no public.%', table_name, v_factory;
    END IF;

    SELECT string_agg(format('%I', c.column_name), ', ' ORDER BY c.ordinal_position),
           string_agg(format('%1$I = fd.%1$I', c.column_name), ', ' ORDER BY c.ordinal_position)
           FILTER (WHERE c.column_name <> 'code'),
           string_agg(format('t.%I', c.column_name), ', ' ORDER BY c.ordinal_position),
           string_agg(format('fd.%I', c.column_name), ', ' ORDER BY c.ordinal_position)
      INTO v_columns, v_set_factory, v_t_columns, v_fd_columns
      FROM information_schema.columns AS c
     WHERE c.table_schema = 'public' AND c.table_name = v_factory;

    -- A shipped row is edited when no factory row equals it in every factory column.
    FOR v_edited IN EXECUTE format($$
        SELECT t.id, t.code::text AS code, t.enabled, EXISTS (SELECT 1 FROM public.%2$I AS fd WHERE fd.code = t.code) AS factory_code
          FROM public.%1$I AS t
         WHERE NOT t.custom
           AND NOT EXISTS (SELECT 1 FROM public.%2$I AS fd WHERE ROW(%3$s) IS NOT DISTINCT FROM ROW(%4$s))
         ORDER BY t.id
    $$, v_table /* %1$I */, v_factory /* %2$I */, v_fd_columns /* %3$s */, v_t_columns /* %4$s */)
    LOOP
        EXECUTE format($$SELECT id FROM public.%1$I WHERE code = $1 AND custom$$, v_table) INTO v_custom_id USING v_edited.code;

        IF v_custom_id IS NULL THEN
            -- The edited row itself becomes custom: its id, and so every reference, stays with the content.
            EXECUTE format($$UPDATE public.%1$I SET custom = true WHERE id = $1$$, v_table) USING v_edited.id;
            CONTINUE;
        END IF;

        -- A custom row with this code already holds the client's content: references move there.
        -- The temporal unit tables are updated as plain rows over all their periods; their
        -- worker.log_base_change triggers have the worker derive statistical_unit again.
        FOR v_reference IN
            SELECT con.conrelid::regclass AS referencing, a.attname AS column_name
              FROM pg_constraint AS con
              JOIN pg_attribute AS a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
             WHERE con.contype = 'f' AND con.confrelid = table_name
             ORDER BY 1, 2
        LOOP
            EXECUTE format($$UPDATE %1$s SET %2$I = $1 WHERE %2$I = $2$$, v_reference.referencing, v_reference.column_name)
              USING v_custom_id, v_edited.id;
        END LOOP;

        -- (enabled, code) is unique, so of two rows with one code exactly one is enabled. When the edited
        -- row is the enabled one, the two swap: the edited row steps aside under a marked code, the
        -- custom row is enabled, and the edited row then returns as the disabled factory row.
        IF v_edited.factory_code THEN
            EXECUTE format($$UPDATE public.%1$I SET code = code || '#vhz18x', enabled = false WHERE id = $1$$, v_table)
              USING v_edited.id;
        ELSE
            EXECUTE format($$DELETE FROM public.%1$I WHERE id = $1$$, v_table) USING v_edited.id;
        END IF;

        IF v_edited.enabled THEN
            -- The content was in use under this code; the custom row now carries it.
            EXECUTE format($$UPDATE public.%1$I SET enabled = true WHERE id = $1 AND NOT enabled$$, v_table) USING v_custom_id;
        END IF;

        IF v_edited.factory_code THEN
            EXECUTE format($$
                UPDATE public.%1$I AS t SET code = fd.code, %3$s
                  FROM public.%2$I AS fd
                 WHERE fd.code = $2 AND t.id = $1
            $$, v_table /* %1$I */, v_factory /* %2$I */, v_set_factory /* %3$s */) USING v_edited.id, v_edited.code;
        END IF;
    END LOOP;

    -- Each factory code with no shipped row returns, disabled. A disabled custom row with the same code
    -- holds the (enabled, code) key; the client's disabled content then stays and reset restores the factory row.
    EXECUTE format($$
        INSERT INTO public.%1$I (%3$s, enabled, custom)
        SELECT %3$s, false, false FROM public.%2$I AS fd
         WHERE NOT EXISTS (SELECT 1 FROM public.%1$I AS t WHERE t.code = fd.code AND (NOT t.custom OR NOT t.enabled))
         ORDER BY fd.code
    $$, v_table /* %1$I */, v_factory /* %2$I */, v_columns /* %3$s */);
END;
$function$
```
