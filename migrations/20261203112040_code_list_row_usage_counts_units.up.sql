-- Migration 20261203112040: code-list row usage counts units (1j6hhw)
--
-- The admin code-list editors refuse to delete a custom row still in use and
-- say how many units use it. A temporal table holds one row per period of a
-- unit, so the count is of distinct unit ids, which only the database can give.

BEGIN;

CREATE FUNCTION public.code_list_row_usage(p_table regclass, p_id integer)
RETURNS TABLE (table_name text, uses bigint)
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = public, pg_temp
AS $code_list_row_usage$
DECLARE
    ref record;
BEGIN
    FOR ref IN
        SELECT c.conrelid::regclass AS referencing_table,
               c.conrelid::regclass::text AS referencing_name,
               a.attname AS referencing_column
          FROM pg_catalog.pg_constraint AS c
          JOIN pg_catalog.pg_attribute AS a
            ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
         WHERE c.contype = 'f'
           AND c.confrelid = p_table
           AND array_length(c.conkey, 1) = 1
           AND c.confdeltype IN ('a', 'r')
         ORDER BY c.conrelid::regclass::text
    LOOP
        table_name := ref.referencing_name;
        EXECUTE format('SELECT count(DISTINCT id) FROM %s WHERE %I = $1',
                       ref.referencing_table, ref.referencing_column)
           INTO uses USING p_id;
        IF uses > 0 THEN
            RETURN NEXT;
        END IF;
    END LOOP;
END;
$code_list_row_usage$;

COMMENT ON FUNCTION public.code_list_row_usage(regclass, integer) IS
'What still uses row p_id of the code-list table p_table, so the row cannot be deleted: for each table whose foreign key to p_table blocks a delete (ON DELETE NO ACTION or RESTRICT), the number of distinct ids pointing at the row. A temporal table such as legal_unit holds one row per period of a unit, so a unit with several periods counts once. Runs as the caller, so row-level security limits what is counted. The admin code-list editors show it when a custom row in use cannot be deleted.';

END;
