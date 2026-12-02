```sql
CREATE OR REPLACE FUNCTION public.user_traces(p_user_id integer)
 RETURNS TABLE(trace_table text, trace_rows bigint)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    _reference record;
    _rows bigint;
BEGIN
    FOR _reference IN
        SELECT c.conrelid::regclass AS table_name, a.attname AS column_name
          FROM pg_constraint AS c
          JOIN pg_attribute AS a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
         WHERE c.confrelid = 'auth.user'::regclass
           AND c.contype = 'f'
           AND c.confdeltype <> 'c'
         ORDER BY c.conrelid::regclass::text, a.attname
    LOOP
        EXECUTE format($sql$SELECT count(*) FROM %1$s WHERE %2$I = $1$sql$,
                       _reference.table_name /* %1$s */, _reference.column_name /* %2$I */)
           INTO _rows
          USING p_user_id;
        IF _rows > 0 THEN
            trace_table := _reference.table_name::text;
            trace_rows := _rows;
            RETURN NEXT;
        END IF;
    END LOOP;
END;
$function$
```
