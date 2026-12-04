BEGIN;

\i test/setup.sql

-- tgy816 (jo.statbus.org job 33, owner 2026-12-04 17:24): the country a location takes when a row
-- gives neither a country nor a region. A file without a country column says nothing about country;
-- a country column with an empty cell says "empty", which Empty keeps or Empty clears answers.
--
--   Country in the file          | New location or new year | Year with a stored location
--   no country column            | domestic default         | stored country stays
--   empty cell, Empty keeps      | domestic default         | stored country stays
--   empty cell, Empty clears     | domestic default         | refused: country can't be emptied
--   country given                | that country             | that country
--
-- Each case below is one job and one unit. Every unit is first stored for 2024 in Austria, so a
-- domestic (NO) country can only come from the default and a kept country shows as AT.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_from date, p_to date, p_empty_cells text, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, review, empty_cells)
    SELECT id, p_slug, p_from, p_to, 'nlr', 'never', p_empty_cells::public.import_empty_cells
      FROM public.import_definition WHERE slug = 'legal_unit_job_provided';
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => p_columns);
$$;

CREATE VIEW pg_temp.physical_location AS
SELECT ei.ident AS tax_ident, l.valid_range, l.address_part1, c.iso_2 AS country
  FROM public.location AS l
  JOIN public.external_ident AS ei ON ei.legal_unit_id = l.legal_unit_id
  JOIN public.country AS c ON c.id = l.country_id
 WHERE l.type = 'physical'
 ORDER BY ei.ident, l.valid_range;

-- 2024: units a-e stored in Austria.
SELECT pg_temp.new_job('import_465_2024', '2024-01-01', '2024-12-31', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_country_iso_2']);
INSERT INTO public.import_465_2024_upload (tax_ident, name, physical_address_part1, physical_country_iso_2) VALUES
    ('910000004', 'Unit a', 'Wien 1', 'AT'),
    ('910000012', 'Unit b', 'Wien 1', 'AT'),
    ('910000020', 'Unit c', 'Wien 1', 'AT'),
    ('910000039', 'Unit d', 'Wien 1', 'AT'),
    ('910000047', 'Unit e', 'Wien 1', 'AT');
CALL worker.process_tasks(p_queue => 'import');

\echo "465.1 the 2024 job stores units a-e in Austria"
SELECT slug, state, imported_rows FROM public.import_job WHERE slug = 'import_465_2024';
SELECT * FROM pg_temp.physical_location;

-- a: no country column, Empty keeps, a new year (2023), as jo job 33.
SELECT pg_temp.new_job('import_465_a', '2023-01-01', '2023-12-31', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1']);
INSERT INTO public.import_465_a_upload (tax_ident, name, physical_address_part1) VALUES ('910000004', 'Unit a', 'Wien 2');
-- b: no country column, Empty clears, 2023-2024: a new year and a stored year.
SELECT pg_temp.new_job('import_465_b', '2023-01-01', '2024-12-31', 'upsert',
       ARRAY['tax_ident', 'name', 'physical_address_part1']);
INSERT INTO public.import_465_b_upload (tax_ident, name, physical_address_part1) VALUES ('910000012', 'Unit b', 'Wien 2');
-- c: empty country cell, Empty keeps, 2023-2024.
SELECT pg_temp.new_job('import_465_c', '2023-01-01', '2024-12-31', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_country_iso_2']);
INSERT INTO public.import_465_c_upload (tax_ident, name, physical_address_part1, physical_country_iso_2) VALUES ('910000020', 'Unit c', 'Wien 2', '');
-- d: empty country cell, Empty clears, a new year (2023) only.
SELECT pg_temp.new_job('import_465_d', '2023-01-01', '2023-12-31', 'upsert',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_country_iso_2']);
INSERT INTO public.import_465_d_upload (tax_ident, name, physical_address_part1, physical_country_iso_2) VALUES ('910000039', 'Unit d', 'Wien 2', '');
-- e: empty country cell, Empty clears, 2023-2024: the stored year's country would be emptied.
SELECT pg_temp.new_job('import_465_e', '2023-01-01', '2024-12-31', 'upsert',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_country_iso_2']);
INSERT INTO public.import_465_e_upload (tax_ident, name, physical_address_part1, physical_country_iso_2) VALUES ('910000047', 'Unit e', 'Wien 2', '');
-- f: a new unit, no country column.
SELECT pg_temp.new_job('import_465_f', '2023-01-01', '2023-12-31', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1']);
INSERT INTO public.import_465_f_upload (tax_ident, name, physical_address_part1) VALUES ('910000055', 'Unit f', 'Oslo 1');
-- g: a new unit, a region column with an empty cell: the missing region is the row's warning.
SELECT pg_temp.new_job('import_465_g', '2023-01-01', '2023-12-31', 'patch',
       ARRAY['tax_ident', 'name', 'physical_address_part1', 'physical_region_code']);
INSERT INTO public.import_465_g_upload (tax_ident, name, physical_address_part1, physical_region_code) VALUES ('910000063', 'Unit g', 'Oslo 2', '');
CALL worker.process_tasks(p_queue => 'import');

\echo "465.2 every job finishes; only e is refused, naming the country; only g, whose file has a region column, warns of its missing region"
SELECT slug, state, imported_rows, error IS NOT NULL AS has_job_error
  FROM public.import_job WHERE slug ~ '^import_465_[a-g]$' ORDER BY slug;
SELECT 'a' AS job, state, errors - 'context' AS errors, warnings FROM public.import_465_a_data
UNION ALL SELECT 'b', state, errors - 'context', warnings FROM public.import_465_b_data
UNION ALL SELECT 'c', state, errors - 'context', warnings FROM public.import_465_c_data
UNION ALL SELECT 'd', state, errors - 'context', warnings FROM public.import_465_d_data
UNION ALL SELECT 'e', state, errors - 'context', warnings FROM public.import_465_e_data
UNION ALL SELECT 'f', state, errors - 'context', warnings FROM public.import_465_f_data
UNION ALL SELECT 'g', state, errors - 'context', warnings FROM public.import_465_g_data
ORDER BY job;

\echo "465.3 a new year or a new unit takes NO; a stored year keeps AT; e is unchanged"
SELECT * FROM pg_temp.physical_location;

ROLLBACK;
