BEGIN;

\i test/setup.sql

-- f2sp06: the rows StatBus ships (custom = false) in its 15 reference tables are what migrations find
-- and change. A user (writing under row-level security) may switch a shipped row on and off, and adds
-- custom rows for anything else; postgres (migrations, the worker) maintains the shipped rows.
-- admin.shipped_row_guard holds the rule; admin.shipped_import_definition_part_guard extends it to a
-- shipped import_definition's steps, source columns and mappings.

-- One INSERT per table: %1$s is the row's key, %2$s its custom flag.
CREATE TEMP TABLE shipped_table (table_name text PRIMARY KEY, key_column text, insert_sql text);
INSERT INTO shipped_table VALUES
  ('activity_category', 'path', $$INSERT INTO public.activity_category (standard_id, path, name, enabled, custom) VALUES (1, '%1$s', 'T %1$s', true, %2$s)$$),
  ('sector', 'path', $$INSERT INTO public.sector (path, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('legal_form', 'code', $$INSERT INTO public.legal_form (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('status', 'code', $$INSERT INTO public.status (code, name, assigned_by_default, used_for_counting, priority, enabled, custom) VALUES ('%1$s', 'T %1$s', false, false, 900 + right('%1$s', 1)::int, true, %2$s)$$),
  ('unit_size', 'code', $$INSERT INTO public.unit_size (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('region_version', 'code', $$INSERT INTO public.region_version (code, name, lasts_to, enabled, custom) VALUES ('%1$s', 'T %1$s', ('1900-01-0' || right('%1$s', 1))::date, true, %2$s)$$),
  ('country', 'iso_2', $$INSERT INTO public.country (iso_2, iso_3, iso_num, name, enabled, custom) VALUES ('%1$s', '%1$s', '%1$s', 'T %1$s', true, %2$s)$$),
  ('foreign_participation', 'code', $$INSERT INTO public.foreign_participation (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('legal_rel_type', 'code', $$INSERT INTO public.legal_rel_type (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('legal_reorg_type', 'code', $$INSERT INTO public.legal_reorg_type (code, name, description, enabled, custom) VALUES ('%1$s', 'T %1$s', 'd', true, %2$s)$$),
  ('power_group_type', 'code', $$INSERT INTO public.power_group_type (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('person_role', 'code', $$INSERT INTO public.person_role (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('tag', 'path', $$INSERT INTO public.tag (path, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('data_source', 'code', $$INSERT INTO public.data_source (code, name, enabled, custom) VALUES ('%1$s', 'T %1$s', true, %2$s)$$),
  ('import_definition', 'slug', $$INSERT INTO public.import_definition (slug, name, valid_time_from, mode, enabled, custom) VALUES ('%1$s', 'T %1$s', 'job_provided', 'legal_unit', true, %2$s)$$);
GRANT SELECT ON shipped_table TO authenticated;

-- Runs one statement; reports 'ok' or the error it raised, with row ids masked.
CREATE FUNCTION pg_temp.attempt(statement text) RETURNS text LANGUAGE plpgsql AS $attempt$
BEGIN
    EXECUTE statement;
    RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
    RETURN regexp_replace(SQLERRM, ' row \d+ ', ' row <id> ');
END;
$attempt$;

-- Every change a user may or may not make, per table. 'zz1' names a shipped row put in by postgres,
-- 'zz2' a shipped row the user tries to insert, 'zz3' a custom row the user adds.
CREATE FUNCTION pg_temp.user_attempts() RETURNS TABLE (table_name text, action text, outcome text)
LANGUAGE plpgsql AS $user_attempts$
DECLARE
    t record;
    shipped text;
    custom text;
BEGIN
    FOR t IN SELECT * FROM pg_temp.shipped_table ORDER BY 1 LOOP
        shipped := format($$UPDATE public.%1$I SET %%s WHERE %2$I = 'zz1'$$, t.table_name, t.key_column);
        custom := format($$public.%1$I WHERE %2$I = 'zz3'$$, t.table_name, t.key_column);
        table_name := t.table_name;
        action := 'rename shipped';          outcome := pg_temp.attempt(format(shipped, $$name = 'Renamed'$$)); RETURN NEXT;
        action := 'disable shipped';         outcome := pg_temp.attempt(format(shipped, 'enabled = false')); RETURN NEXT;
        action := 'enable shipped';          outcome := pg_temp.attempt(format(shipped, 'enabled = true')); RETURN NEXT;
        action := 'make shipped custom';     outcome := pg_temp.attempt(format(shipped, 'custom = true')); RETURN NEXT;
        action := 'insert shipped';          outcome := pg_temp.attempt(format(t.insert_sql, 'zz2', 'false')); RETURN NEXT;
        action := 'delete shipped';          outcome := pg_temp.attempt(format($$DELETE FROM public.%1$I WHERE %2$I = 'zz1'$$, t.table_name, t.key_column)); RETURN NEXT;
        action := 'add custom';              outcome := pg_temp.attempt(format(t.insert_sql, 'zz3', 'true')); RETURN NEXT;
        action := 'rename custom';           outcome := pg_temp.attempt(format($$UPDATE %s$$, replace(custom, ' WHERE ', $$ SET name = 'Renamed custom' WHERE $$))); RETURN NEXT;
        action := 'delete custom';           outcome := pg_temp.attempt(format($$DELETE FROM %s$$, custom)); RETURN NEXT;
    END LOOP;
END;
$user_attempts$;

-- The shipped row each user works on, as a migration would put it in.
SELECT pg_temp.attempt(format(insert_sql, 'zz1', 'false')) AS postgres_inserts_shipped_zz1, table_name
  FROM shipped_table ORDER BY table_name;

\echo "An admin user may switch a shipped row on and off and keep custom rows; every other change to what is shipped is refused:"
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT * FROM pg_temp.user_attempts();

\echo "A regular user may not write these tables at all:"
CALL test.set_user_from_email('test.regular@statbus.org');
SELECT action, replace(outcome, table_name, '<table>') AS outcome, count(*) AS tables
  FROM pg_temp.user_attempts() GROUP BY 1, 2 ORDER BY 1, 2;

\echo "postgres, as a migration runs, renames, inserts and deletes shipped rows:"
RESET ROLE;
SELECT t.table_name,
       pg_temp.attempt(format($$UPDATE public.%1$I SET name = 'Renamed by migration' WHERE %2$I = 'zz1'$$, t.table_name, t.key_column)) AS rename_shipped,
       pg_temp.attempt(format(t.insert_sql, 'zz4', 'false')) AS insert_shipped,
       pg_temp.attempt(format($$DELETE FROM public.%1$I WHERE %2$I IN ('zz1', 'zz4')$$, t.table_name, t.key_column)) AS delete_shipped
  FROM shipped_table AS t ORDER BY 1;

\echo "A shipped import definition's steps, source columns and mappings are shipped with it:"
CALL test.set_user_from_email('test.admin@statbus.org');
SELECT pg_temp.attempt($$DELETE FROM public.import_definition_step WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_job_provided') AND step_id = (SELECT min(step_id) FROM public.import_definition_step WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_job_provided'))$$) AS remove_step,
       pg_temp.attempt($$UPDATE public.import_source_column SET column_name = column_name || '_x' WHERE id = (SELECT min(id) FROM public.import_source_column WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_job_provided'))$$) AS rename_source_column,
       pg_temp.attempt($$DELETE FROM public.import_mapping WHERE id = (SELECT min(id) FROM public.import_mapping WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'legal_unit_job_provided'))$$) AS remove_mapping;

\echo "A custom import definition's parts are the user's to change:"
SELECT pg_temp.attempt($$INSERT INTO public.import_definition (slug, name, valid_time_from, mode, enabled, custom) VALUES ('zz_custom_def', 'Custom def', 'job_provided', 'legal_unit', true, true)$$) AS add_definition,
       pg_temp.attempt($$INSERT INTO public.import_source_column (definition_id, column_name, priority) SELECT id, 'tax_ident', 1 FROM public.import_definition WHERE slug = 'zz_custom_def'$$) AS add_source_column,
       pg_temp.attempt($$UPDATE public.import_source_column SET column_name = 'name' WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'zz_custom_def')$$) AS rename_source_column,
       pg_temp.attempt($$DELETE FROM public.import_source_column WHERE definition_id = (SELECT id FROM public.import_definition WHERE slug = 'zz_custom_def')$$) AS remove_source_column;

ROLLBACK;
