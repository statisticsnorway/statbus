BEGIN;

\i test/setup.sql

-- 8p81cc (owner 2026-12-21): the generic unit update definitions (mode generic_unit) find each row's
-- unit by its identifier, legal unit or establishment, and update its physical and postal location
-- (with coordinates), contact and statistical variables. Only the columns the file gives change
-- (dbmsxy). A row whose identifiers match no unit, or both a legal unit and an establishment, is
-- refused in analysis with the reason.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_columns text[])
RETURNS void LANGUAGE sql AS $$
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, edit_comment, review)
    SELECT id, p_slug, '2025-01-01', 'infinity', 'nlr', 'Test 485 ' || p_slug, 'never'
      FROM public.import_definition WHERE slug = p_definition;
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => p_columns);
$$;

-- Every unit's identifiers, physical location and contact, legal units and establishments alike.
CREATE VIEW pg_temp.unit_state AS
SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit' ELSE 'establishment' END AS unit_type,
       ei.ident, l.address_part1, l.latitude, l.longitude, c.email_address, c.phone_number, c.web_address
  FROM public.external_ident AS ei
  JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
  LEFT JOIN public.location AS l ON l.type = 'physical'
        AND (l.legal_unit_id = ei.legal_unit_id OR l.establishment_id = ei.establishment_id)
  LEFT JOIN public.contact AS c
        ON (c.legal_unit_id = ei.legal_unit_id OR c.establishment_id = ei.establishment_id)
 WHERE ei.ident LIKE '485%'
 ORDER BY ei.ident;

-- Three legal units and two establishments, each with an address and a web address.
SELECT pg_temp.new_job('import_485_lu', 'legal_unit_job_provided',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1', 'web_address']);
INSERT INTO public.import_485_lu_upload (tax_ident, name, sector_code, physical_address_part1, web_address) VALUES
    ('485000001', 'Legal unit one', '1110', 'Storgata 1', 'one.no'),
    ('485000002', 'Legal unit two', '1110', 'Storgata 2', 'two.no'),
    ('485000003', 'Legal unit three', '1110', 'Storgata 3', 'three.no');
SELECT pg_temp.new_job('import_485_es', 'establishment_without_lu_job_provided',
       ARRAY['tax_ident', 'stat_ident', 'name', 'physical_address_part1', 'web_address']);
INSERT INTO public.import_485_es_upload (tax_ident, stat_ident, name, physical_address_part1, web_address) VALUES
    ('485000011', '485000911', 'Establishment one', 'Lillegata 1', 'est-one.no'),
    ('485000012', '485000912', 'Establishment two', 'Lillegata 2', 'est-two.no');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count FROM public.import_job WHERE slug IN ('import_485_lu', 'import_485_es') ORDER BY slug;
SELECT * FROM pg_temp.unit_state;

\echo "485.1 coordinates for two legal units and one establishment update exactly those three units"
SELECT pg_temp.new_job('import_485_coord', 'generic_unit_stats_update_job_provided',
       ARRAY['tax_ident', 'latitude', 'longitude']);
INSERT INTO public.import_485_coord_upload (tax_ident, latitude, longitude) VALUES
    ('485000001', '59.911491', '10.757933'),
    ('485000002', '60.391263', '5.322054'),
    ('485000011', '63.430515', '10.395053');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count FROM public.import_job WHERE slug = 'import_485_coord';
SELECT tax_ident_raw, action, errors FROM public.import_485_coord_data ORDER BY row_id;
SELECT * FROM pg_temp.unit_state;

\echo "485.2 an email and a phone number for one legal unit and one establishment update exactly those two contacts"
SELECT pg_temp.new_job('import_485_contact', 'generic_unit_stats_update_job_provided',
       ARRAY['tax_ident', 'email_address', 'phone_number']);
INSERT INTO public.import_485_contact_upload (tax_ident, email_address, phone_number) VALUES
    ('485000003', 'three@example.no', '22000003'),
    ('485000012', 'est-two@example.no', '22000012');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count FROM public.import_job WHERE slug = 'import_485_contact';
SELECT tax_ident_raw, action, errors FROM public.import_485_contact_data ORDER BY row_id;
SELECT * FROM pg_temp.unit_state;

\echo "485.3 a row whose identifiers match no unit, or a legal unit and an establishment, is refused with the reason"
SELECT pg_temp.new_job('import_485_refused', 'generic_unit_stats_update_job_provided',
       ARRAY['tax_ident', 'stat_ident', 'latitude', 'longitude']);
INSERT INTO public.import_485_refused_upload (tax_ident, stat_ident, latitude, longitude) VALUES
    ('485000099', NULL, '61.0', '9.0'),
    ('485000001', '485000911', '62.0', '8.0');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count FROM public.import_job WHERE slug = 'import_485_refused';
SELECT tax_ident_raw, stat_ident_raw, state, action, errors FROM public.import_485_refused_data ORDER BY row_id;
SELECT * FROM pg_temp.unit_state;

\echo "485.4 the generic unit update definitions offer the columns both unit types store"
-- Each source column of a generic definition, and whether the legal unit and the establishment
-- definitions (or the job's own valid time) offer it too.
SELECT d.slug, sc.column_name,
       EXISTS (SELECT 1 FROM public.import_source_column AS o JOIN public.import_definition AS od ON od.id = o.definition_id
                WHERE od.slug = 'legal_unit_source_dates' AND o.column_name = sc.column_name) AS legal_unit_has,
       EXISTS (SELECT 1 FROM public.import_source_column AS o JOIN public.import_definition AS od ON od.id = o.definition_id
                WHERE od.slug = 'establishment_without_lu_source_dates' AND o.column_name = sc.column_name) AS establishment_has
  FROM public.import_definition AS d
  JOIN public.import_source_column AS sc ON sc.definition_id = d.id
 WHERE d.slug LIKE 'generic_unit%'
 ORDER BY d.slug, sc.priority;
SELECT d.slug, d.name, d.valid, array_agg(s.code ORDER BY s.priority) AS steps
  FROM public.import_definition AS d
  JOIN public.import_definition_step AS ds ON ds.definition_id = d.id
  JOIN public.import_step AS s ON s.id = ds.step_id
 WHERE d.slug LIKE 'generic_unit%'
 GROUP BY d.slug, d.name, d.valid ORDER BY d.slug;

ROLLBACK;
