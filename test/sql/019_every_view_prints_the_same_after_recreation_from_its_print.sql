BEGIN;

\i test/setup.sql

\echo "Test: every view prints the same definition after it is recreated from that print"
\echo "-------------------------------------------------------------------------------"
\echo "pg_dump/restore and the seed's incremental build create each view from pg_get_viewdef."
\echo "A view whose print changes on that round trip (for example a UNION branch with unnamed"
\echo "columns, which a restored copy names AS text, AS make_date, ...) differs between a migrated"
\echo "and a restored database, and doc/db flips with how its source database was made."
\echo "Each view is recreated from its print; its print afterwards equals the print before."

CREATE TEMP TABLE view_print_before ON COMMIT DROP AS
SELECT c.oid,
       format('%I.%I', n.nspname, c.relname) AS view_name,
       c.reloptions,
       pg_get_viewdef(c.oid) AS definition
FROM pg_catalog.pg_class AS c
JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
WHERE c.relkind = 'v'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema')
  AND n.nspname NOT LIKE 'pg\_%';

DO $$
DECLARE
    v record;
BEGIN
    FOR v IN SELECT * FROM view_print_before ORDER BY view_name LOOP
        EXECUTE format('CREATE OR REPLACE VIEW %s%s AS %s',
            v.view_name,
            CASE WHEN v.reloptions IS NOT NULL
                 THEN format(' WITH (%s)', array_to_string(v.reloptions, ', '))
                 ELSE '' END,
            v.definition);
    END LOOP;
END;
$$;

\echo "Views whose print changed on recreation (none):"
SELECT b.view_name
FROM view_print_before AS b
WHERE pg_get_viewdef(b.oid) IS DISTINCT FROM b.definition
ORDER BY b.view_name;

SELECT bool_and(pg_get_viewdef(b.oid) = b.definition) AS every_view_prints_the_same
FROM view_print_before AS b;

ROLLBACK;
