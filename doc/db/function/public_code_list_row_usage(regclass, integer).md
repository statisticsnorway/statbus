```sql
CREATE OR REPLACE FUNCTION public.code_list_row_usage(p_table regclass, p_id integer)
 RETURNS TABLE(table_name text, uses bigint)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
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
$function$
```
