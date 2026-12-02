BEGIN;

\i test/setup.sql

-- me90tg: a name is defined in its list table and every screen reads it from there. The search filters read
-- data_source_used, sector_used, legal_form_used, region_used, activity_category_used and country_used; the
-- worker decides which rows are used, and a renamed or disabled list row shows its current name or leaves the
-- filter at once, with no worker run in between.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all

SELECT id AS user_id FROM auth.user LIMIT 1 \gset
SELECT id AS active_id FROM public.status WHERE code = 'active' LIMIT 1 \gset
-- Custom rows: a shipped row keeps its name, an installation's own row can be renamed.
INSERT INTO public.sector (path, name, enabled, custom) VALUES ('9456', 'Sector 456', true, true) RETURNING id AS sector_id, code AS sector_code \gset
INSERT INTO public.data_source (code, name, enabled, custom) VALUES ('ds456', 'Source 456', true, true) RETURNING id AS data_source_id, code AS data_source_code \gset

INSERT INTO public.enterprise (short_name, edit_by_user_id, edit_comment) VALUES ('EN-NAMES', :user_id, 'me90tg');
INSERT INTO public.legal_unit (valid_from, name, enterprise_id, primary_for_enterprise, status_id, sector_id, data_source_id, edit_by_user_id, edit_comment)
SELECT '2024-01-01', 'LU-NAMES', en.id, true, :active_id, :sector_id, :data_source_id, :user_id, 'me90tg'
FROM public.enterprise AS en WHERE en.short_name = 'EN-NAMES';

CALL worker.process_tasks(p_queue => 'analytics');

\echo
\echo "456.1 the unit's data source and sector are in the filters' lists with their names"
SELECT code, name FROM public.data_source_used WHERE code = :'data_source_code';
SELECT code, name FROM public.sector_used WHERE code = :'sector_code';

UPDATE public.data_source SET name = 'Renamed source 456' WHERE id = :data_source_id;
UPDATE public.sector SET name = 'Renamed sector 456' WHERE id = :sector_id;

\echo
\echo "456.2 renamed in their lists, the filters show the new names at once (no worker run)"
SELECT code, name FROM public.data_source_used WHERE code = :'data_source_code';
SELECT code, name FROM public.sector_used WHERE code = :'sector_code';

UPDATE public.data_source SET enabled = false WHERE id = :data_source_id;

\echo
\echo "456.3 a data source disabled in its list leaves the filter at once"
SELECT count(*) AS listed FROM public.data_source_used WHERE code = :'data_source_code';

ROLLBACK;
