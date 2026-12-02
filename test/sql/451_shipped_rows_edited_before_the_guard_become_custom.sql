BEGIN;

\i test/setup.sql

-- vhz18x: installations edited shipped unit_size, data_source and status rows in place before
-- admin.shipped_row_guard (Morocco renamed unit sizes to GE/TPE/PE/ME, data sources to DCN/DGI/...).
-- admin.shipped_rows_edited_become_custom, run by the migration on each table, keeps the client's content
-- as custom rows that every unit still points at, and brings the shipped rows back to their factory values,
-- disabled. public.reset then restores factory defaults when run by an admin.

-- Settings, so the worker derives statistical units.
CALL test.set_user_from_email('test.admin@statbus.org');
\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all
RESET ROLE;

-- Planted as postgres, as the admin pages wrote them before the guard:
--   edited code:  unit_size sml -> PE, data_source nlr -> DCN, status: a shipped row 'closed' no factory has
--   edited name:  unit_size tny 'TPE', data_source ntr 'DGI', status active 'Actif'
--   overlap:      unit_size med 'Moyenne' and data_source survey 'Enquete' and status passive 'Inactif',
--                 each next to a disabled custom row with the same code and content
--   untouched:    unit_size lrg, data_source mi, census
--   removed:      data_source other (a factory code with no shipped row)
UPDATE public.unit_size SET code = 'PE', name = 'Petite entreprise' WHERE code = 'sml' AND NOT custom;
UPDATE public.unit_size SET name = 'TPE' WHERE code = 'tny' AND NOT custom;
UPDATE public.unit_size SET name = 'Moyenne' WHERE code = 'med' AND NOT custom;
INSERT INTO public.unit_size (code, name, enabled, custom) VALUES ('med', 'Moyenne', false, true);
UPDATE public.data_source SET code = 'DCN', name = 'Direction du commerce' WHERE code = 'nlr' AND NOT custom;
UPDATE public.data_source SET name = 'DGI' WHERE code = 'ntr' AND NOT custom;
UPDATE public.data_source SET name = 'Enquete' WHERE code = 'survey' AND NOT custom;
INSERT INTO public.data_source (code, name, enabled, custom) VALUES ('survey', 'Enquete', false, true);
DELETE FROM public.data_source WHERE code = 'other' AND NOT custom;
UPDATE public.status SET name = 'Actif' WHERE code = 'active' AND NOT custom;
UPDATE public.status SET name = 'Inactif' WHERE code = 'passive' AND NOT custom;
INSERT INTO public.status (code, name, assigned_by_default, used_for_counting, priority, enabled, custom)
VALUES ('passive', 'Inactif', false, false, 21, false, true),
       ('closed', 'Ferme', false, false, 30, true, false);

INSERT INTO public.enterprise (short_name, edit_by_user_id, edit_comment)
SELECT 'T451', id, 'Test 451 enterprise' FROM auth.user ORDER BY id LIMIT 1;

-- One legal unit and one establishment per case.
CREATE TEMP TABLE planted (name text, unit_size text, data_source text, status text);
INSERT INTO planted VALUES
  ('T451 edited code', 'PE', 'DCN', 'closed'),
  ('T451 edited name', 'tny', 'ntr', 'active'),
  ('T451 overlap', 'med', 'survey', 'passive'),
  ('T451 untouched', 'lrg', 'mi', 'active');

INSERT INTO public.legal_unit (valid_from, name, enterprise_id, primary_for_enterprise, status_id, unit_size_id, data_source_id, edit_by_user_id, edit_comment)
SELECT '2020-01-01'::date, p.name, e.id, p.name = 'T451 edited code',
       (SELECT id FROM public.status WHERE code = p.status AND enabled),
       (SELECT id FROM public.unit_size WHERE code = p.unit_size AND enabled),
       (SELECT id FROM public.data_source WHERE code = p.data_source AND enabled),
       e.edit_by_user_id, 'Test 451'
  FROM planted AS p CROSS JOIN public.enterprise AS e WHERE e.short_name = 'T451';

INSERT INTO public.establishment (valid_from, name, legal_unit_id, primary_for_legal_unit, status_id, unit_size_id, data_source_id, edit_by_user_id, edit_comment)
SELECT '2020-01-01'::date, lu.name || ' es', lu.id, true, lu.status_id, lu.unit_size_id, lu.data_source_id, lu.edit_by_user_id, 'Test 451'
  FROM public.legal_unit AS lu WHERE lu.name LIKE 'T451 %';

-- What each unit shows: the code and name of its unit size, data source and status.
CREATE TEMP VIEW unit_shows AS
SELECT u.name, us.code AS unit_size, us.name AS unit_size_name, ds.code AS data_source, ds.name AS data_source_name,
       st.code AS status, st.name AS status_name
  FROM (SELECT name, unit_size_id, data_source_id, status_id FROM public.legal_unit WHERE name LIKE 'T451 %'
        UNION ALL
        SELECT name, unit_size_id, data_source_id, status_id FROM public.establishment WHERE name LIKE 'T451 %') AS u
  JOIN public.unit_size AS us ON us.id = u.unit_size_id
  JOIN public.data_source AS ds ON ds.id = u.data_source_id
  JOIN public.status AS st ON st.id = u.status_id;

CREATE TEMP TABLE shown_before AS SELECT * FROM unit_shows;
CREATE TEMP TABLE ids_before AS
SELECT 'unit_size' AS t, code::text, id FROM public.unit_size
UNION ALL SELECT 'data_source', code, id FROM public.data_source
UNION ALL SELECT 'status', code::text, id FROM public.status;

\echo "451.1: what each unit shows before"
SELECT * FROM shown_before ORDER BY name;

\echo "451.2: the repair, as the migration runs it"
SELECT admin.shipped_rows_edited_become_custom('public.unit_size');
SELECT admin.shipped_rows_edited_become_custom('public.data_source');
SELECT admin.shipped_rows_edited_become_custom('public.status');

\echo "451.3: each unit shows what it showed before (no rows)"
(SELECT * FROM shown_before EXCEPT SELECT * FROM unit_shows)
UNION ALL
(SELECT * FROM unit_shows EXCEPT SELECT * FROM shown_before);

\echo "451.4: the rows; kept_id: the row has an id its code had before; the client's content keeps its id"
SELECT us.code, us.name, us.enabled, us.custom,
       EXISTS (SELECT 1 FROM ids_before AS b WHERE b.t = 'unit_size' AND b.code = us.code AND b.id = us.id) AS kept_id
  FROM public.unit_size AS us ORDER BY us.custom, us.code;
SELECT ds.code, ds.name, ds.enabled, ds.custom,
       EXISTS (SELECT 1 FROM ids_before AS b WHERE b.t = 'data_source' AND b.code = ds.code AND b.id = ds.id) AS kept_id
  FROM public.data_source AS ds ORDER BY ds.custom, ds.code;
SELECT st.code, st.name, st.assigned_by_default, st.used_for_counting, st.priority, st.enabled, st.custom
  FROM public.status AS st ORDER BY st.custom, st.code;

-- Shipped import definitions follow the client's data source too; reset points them back at shipped ones.
SELECT ds.code, ds.name, ds.custom, count(*) AS shipped_definitions
  FROM public.import_definition AS d JOIN public.data_source AS ds ON ds.id = d.data_source_id
 WHERE NOT d.custom GROUP BY ds.code, ds.name, ds.custom ORDER BY ds.code;

\echo "451.5: every shipped row equals its factory row, and every factory code has a shipped row (no rows)"
SELECT 'unit_size' AS t, code FROM (SELECT code, name FROM public.unit_size WHERE NOT custom
                                    EXCEPT SELECT code, name FROM public.unit_size_factory_default) AS d
UNION ALL
SELECT 'unit_size', code FROM (SELECT code, name FROM public.unit_size_factory_default
                               EXCEPT SELECT code, name FROM public.unit_size WHERE NOT custom) AS d
UNION ALL
SELECT 'data_source', code FROM (SELECT code, name FROM public.data_source WHERE NOT custom
                                 EXCEPT SELECT code, name FROM public.data_source_factory_default) AS d
UNION ALL
SELECT 'data_source', code FROM (SELECT code, name FROM public.data_source_factory_default
                                 EXCEPT SELECT code, name FROM public.data_source WHERE NOT custom) AS d
UNION ALL
SELECT 'status', code FROM (SELECT code, name, assigned_by_default, used_for_counting, priority FROM public.status WHERE NOT custom
                            EXCEPT SELECT code, name, assigned_by_default, used_for_counting, priority FROM public.status_factory_default) AS d
UNION ALL
SELECT 'status', code FROM (SELECT code, name, assigned_by_default, used_for_counting, priority FROM public.status_factory_default
                            EXCEPT SELECT code, name, assigned_by_default, used_for_counting, priority FROM public.status WHERE NOT custom) AS d;

\echo "451.6: the derived statistical units show the client's content"
SET client_min_messages TO WARNING;
CALL worker.process_tasks(p_queue => 'analytics');
RESET client_min_messages;
SELECT unit_type, name, unit_size_code, status_code, data_source_codes
  FROM public.statistical_unit WHERE name LIKE 'T451 %' ORDER BY unit_type, name;

\echo "451.7: running the repair again changes nothing (no rows)"
CREATE TEMP TABLE rows_once AS
SELECT 'unit_size' AS t, id, code::text, name, enabled, custom FROM public.unit_size
UNION ALL SELECT 'data_source', id, code, name, enabled, custom FROM public.data_source
UNION ALL SELECT 'status', id, code::text, name, enabled, custom FROM public.status;
SELECT admin.shipped_rows_edited_become_custom('public.unit_size');
SELECT admin.shipped_rows_edited_become_custom('public.data_source');
SELECT admin.shipped_rows_edited_become_custom('public.status');
(SELECT * FROM rows_once
 EXCEPT
 (SELECT 'unit_size', id, code::text, name, enabled, custom FROM public.unit_size
  UNION ALL SELECT 'data_source', id, code, name, enabled, custom FROM public.data_source
  UNION ALL SELECT 'status', id, code::text, name, enabled, custom FROM public.status));

\echo "451.8: reset to factory defaults, run by an admin, restores the shipped rows enabled"
CALL test.set_user_from_email('test.admin@statbus.org');
SET client_min_messages TO WARNING;
SELECT public.reset(true, 'customisation') IS NOT NULL AS reset_ran;
RESET client_min_messages;
RESET ROLE;
SELECT code, name, enabled, custom FROM public.unit_size ORDER BY code;
SELECT code, name, enabled, custom FROM public.data_source ORDER BY code;
SELECT code, name, priority, enabled, custom FROM public.status ORDER BY code;
SELECT ds.code, count(*) AS shipped_definitions
  FROM public.import_definition AS d JOIN public.data_source AS ds ON ds.id = d.data_source_id
 WHERE NOT d.custom GROUP BY ds.code ORDER BY ds.code;

\echo "451.9: a regular user may not reset"
CALL test.set_user_from_email('test.regular@statbus.org');
SAVEPOINT regular_reset;
\set ON_ERROR_STOP off
SELECT public.reset(true, 'customisation');
\set ON_ERROR_STOP on
ROLLBACK TO SAVEPOINT regular_reset;
RESET ROLE;

ROLLBACK;
