BEGIN;

\i test/setup.sql

-- 5necw2: each region says what its code is (public.region_kind): a place, a code with no place
-- (airspace, continental shelf, abroad), or 'not stated' (99 Uoppgitt). The region upload takes it
-- from an optional kind column; a file without it keeps today's meaning, place. A unit on an
-- unknown region has no region in its statistical_unit row, so the missing_region check (id 1)
-- lists it, as the Units Missing Region card and the Regions map's 'without a region' count it.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/demo/getting-started.sql
\o
\set ECHO all

SET client_min_messages TO warning;

\echo "433.1 A file without a kind column stores places"
\copy public.region_upload(path,name) FROM stdin WITH (FORMAT csv, DELIMITER ',');
90,Kind test place
\.
SELECT path, name, kind FROM public.region WHERE path = '90';

\echo "433.2 A file with a kind column stores place, no_place and unknown"
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
91,Kind test place given,place
92,Continental shelf,no_place
99,Not stated,unknown
\.
SELECT path, name, kind FROM public.region WHERE path IN ('90', '91', '92', '99') ORDER BY path;

\echo "433.3 An empty kind keeps the stored one; the view returns the kind"
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
92,Continental shelf,
\.
SELECT path, name, kind FROM public.region_upload WHERE path IN ('92', '99') ORDER BY path;

\echo "433.4 A kind that is not one of the three is refused"
SAVEPOINT bad_kind;
\copy public.region_upload(path,name,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
93,Bad kind,sea
\.
ROLLBACK TO bad_kind;
SELECT count(*) AS regions_at_93 FROM public.region WHERE path = '93';

RESET client_min_messages;

-- Two legal units in the installation's country: one on a place, one on the 'not stated' region.
SELECT id AS user_id FROM auth.user LIMIT 1 \gset
SELECT id AS active_id FROM public.status WHERE code = 'active' LIMIT 1 \gset
SELECT country_id AS home_id FROM public.settings \gset
SELECT id AS place_id FROM public.region WHERE path = '90' \gset
SELECT id AS unknown_id FROM public.region WHERE path = '99' \gset

INSERT INTO public.enterprise (short_name, edit_by_user_id, edit_comment)
VALUES ('EN-ON-PLACE', :user_id, '5necw2'), ('EN-ON-UNKNOWN', :user_id, '5necw2');
INSERT INTO public.legal_unit (valid_from, name, enterprise_id, primary_for_enterprise, status_id, edit_by_user_id, edit_comment)
SELECT '2020-01-01'::date, substr(en.short_name, 4), en.id, true, :active_id, :user_id, '5necw2'
FROM public.enterprise AS en WHERE en.short_name IN ('EN-ON-PLACE', 'EN-ON-UNKNOWN');
INSERT INTO public.location (valid_from, valid_to, type, address_part1, region_id, country_id, legal_unit_id, edit_by_user_id, edit_comment)
SELECT '2020-01-01'::date, 'infinity'::date, 'physical', 'Street 1',
       CASE lu.name WHEN 'ON-PLACE' THEN :place_id ELSE :unknown_id END, :home_id, lu.id, :user_id, '5necw2'
FROM public.legal_unit AS lu WHERE lu.name IN ('ON-PLACE', 'ON-UNKNOWN');

CALL worker.process_tasks(p_queue => 'analytics');

\echo "433.5 The unit on the unknown region has no region and is listed by missing_region (1)"
SELECT su.name, su.physical_region_path, 1 = ANY (su.quality_check_ids) AS missing_region
FROM public.statistical_unit AS su
WHERE su.unit_type = 'legal_unit' AND su.name IN ('ON-PLACE', 'ON-UNKNOWN')
ORDER BY su.name;

\echo "433.6 A region that becomes unknown re-derives its units, which then count as missing"
CREATE TEMP TABLE missing_before AS
SELECT units FROM public.quality_check_count(current_date) WHERE check_id = 1;
\copy public.region_upload(path,kind) FROM stdin WITH (FORMAT csv, DELIMITER ',');
90,unknown
\.
CALL worker.process_tasks(p_queue => 'analytics');
SELECT su.name, su.physical_region_path, 1 = ANY (su.quality_check_ids) AS missing_region
FROM public.statistical_unit AS su
WHERE su.unit_type = 'legal_unit' AND su.name IN ('ON-PLACE', 'ON-UNKNOWN')
ORDER BY su.name;
SELECT c.units - b.units AS missing_region_count_change
FROM public.quality_check_count(current_date) AS c, missing_before AS b WHERE c.check_id = 1;

ROLLBACK;
