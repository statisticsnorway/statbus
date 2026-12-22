BEGIN;

\i test/setup.sql

-- xwpe47 (owner 2026-12-21, 2026-12-22): an update job changes units that exist. A Unit Update
-- writes a unit's location for the row's valid time where the unit exists, as UPDATE FOR PORTION OF
-- does: a row reaching before the unit's start or after its end is narrowed to the stretch the unit
-- covers. A row over a gap between the unit's versions is refused in analysis with the gap named,
-- and the job finishes for its other rows. An Update-only legal unit job refuses all three rows in
-- its own terms (2tsdqp: a row reaching where the unit has no version needs a name).

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

-- A job on a definition, with its strategy, valid from p_from, stating the file's columns.
CREATE FUNCTION pg_temp.new_job(p_slug text, p_definition text, p_strategy public.import_strategy, p_from date, p_columns text[], p_to date DEFAULT 'infinity')
RETURNS void LANGUAGE sql AS $$
    -- The shipped definition is configured as a migration would (postgres): admin.shipped_row_guard keeps users to enabled.
    SELECT set_config('test.user_role_486', current_user, true), set_config('role', 'postgres', true);
    UPDATE public.import_definition SET strategy = p_strategy WHERE slug = p_definition;
    SELECT set_config('role', current_setting('test.user_role_486'), true);
    SELECT set_config('test.upload_columns_default', 'off', true);
    INSERT INTO public.import_job (definition_id, slug, default_valid_from, default_valid_to, default_data_source_code, edit_comment, review)
    SELECT id, p_slug, p_from, p_to, 'nlr', 'Test 486 ' || p_slug, 'never'
      FROM public.import_definition WHERE slug = p_definition;
    SELECT set_config('test.upload_columns_default', 'on', true);
    SELECT count(*) FROM public.import_job_accept_upload_columns(
        p_job_id => (SELECT id FROM public.import_job WHERE slug = p_slug),
        p_column_names => p_columns);
$$;

-- Every unit's versions with its physical address, by tax_ident.
CREATE VIEW pg_temp.unit_state AS
SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit' ELSE 'establishment' END AS unit_type,
       ei.ident, l.valid_from, l.valid_until, l.address_part1
  FROM public.external_ident AS ei
  JOIN public.external_ident_type AS eit ON eit.id = ei.type_id AND eit.code = 'tax_ident'
  LEFT JOIN public.location AS l ON l.type = 'physical'
        AND (l.legal_unit_id = ei.legal_unit_id OR l.establishment_id = ei.establishment_id)
 WHERE ei.ident LIKE '486%'
 ORDER BY ei.ident, l.valid_from;

-- A legal unit and an establishment valid from 2024-01-01, and a legal unit and an establishment
-- valid only from 2025-06-01.
SELECT pg_temp.new_job('import_486_lu_early', 'legal_unit_job_provided', 'insert_or_update', '2024-01-01',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1']);
INSERT INTO public.import_486_lu_early_upload (tax_ident, name, sector_code, physical_address_part1) VALUES
    ('486000001', 'Early legal unit', '1110', 'Storgata 1');
SELECT pg_temp.new_job('import_486_lu_late', 'legal_unit_job_provided', 'insert_or_update', '2025-06-01',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1']);
INSERT INTO public.import_486_lu_late_upload (tax_ident, name, sector_code, physical_address_part1) VALUES
    ('486000002', 'Late legal unit', '1110', 'Storgata 2');
SELECT pg_temp.new_job('import_486_es_early', 'establishment_without_lu_job_provided', 'insert_or_update', '2024-01-01',
       ARRAY['tax_ident', 'name', 'physical_address_part1']);
INSERT INTO public.import_486_es_early_upload (tax_ident, name, physical_address_part1) VALUES
    ('486000011', 'Early establishment', 'Lillegata 1');
SELECT pg_temp.new_job('import_486_es_late', 'establishment_without_lu_job_provided', 'insert_or_update', '2025-06-01',
       ARRAY['tax_ident', 'name', 'physical_address_part1']);
INSERT INTO public.import_486_es_late_upload (tax_ident, name, physical_address_part1) VALUES
    ('486000012', 'Late establishment', 'Lillegata 2');
-- A legal unit that ends on 2025-05-31, and a legal unit valid 2024-01-01..2025-02-28 and again from 2025-06-01.
SELECT pg_temp.new_job('import_486_lu_ends', 'legal_unit_job_provided', 'insert_or_update', '2024-01-01',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1'], '2025-05-31');
INSERT INTO public.import_486_lu_ends_upload (tax_ident, name, sector_code, physical_address_part1) VALUES
    ('486000003', 'Ending legal unit', '1110', 'Storgata 3');
SELECT pg_temp.new_job('import_486_lu_hole_a', 'legal_unit_job_provided', 'insert_or_update', '2024-01-01',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1'], '2025-02-28');
INSERT INTO public.import_486_lu_hole_a_upload (tax_ident, name, sector_code, physical_address_part1) VALUES
    ('486000004', 'Holed legal unit', '1110', 'Storgata 4');
CALL worker.process_tasks(p_queue => 'import');
SELECT pg_temp.new_job('import_486_lu_hole_b', 'legal_unit_job_provided', 'insert_or_update', '2025-06-01',
       ARRAY['tax_ident', 'name', 'sector_code', 'physical_address_part1']);
INSERT INTO public.import_486_lu_hole_b_upload (tax_ident, name, sector_code, physical_address_part1) VALUES
    ('486000004', 'Holed legal unit', '1110', 'Storgata 4');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count FROM public.import_job WHERE slug LIKE 'import_486%' ORDER BY slug;
SELECT * FROM pg_temp.unit_state;

\echo "486.1 a Unit Update from 2025-01-01 writes the late units from 2025-06-01 and the ending unit until 2025-05-31, and refuses the unit with a gap, naming the gap"
SELECT pg_temp.new_job('import_486_generic', 'generic_unit_stats_update_job_provided', 'update_only', '2025-01-01',
       ARRAY['tax_ident', 'physical_address_part1']);
INSERT INTO public.import_486_generic_upload (tax_ident, physical_address_part1) VALUES
    ('486000001', 'Storgata 1 B'),
    ('486000002', 'Storgata 2 B'),
    ('486000011', 'Lillegata 1 B'),
    ('486000012', 'Lillegata 2 B'),
    ('486000003', 'Storgata 3 B'),
    ('486000004', 'Storgata 4 B');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count, error FROM public.import_job WHERE slug = 'import_486_generic';
SELECT tax_ident_raw, valid_from, valid_until, state, action, errors FROM public.import_486_generic_data ORDER BY row_id;
SELECT * FROM pg_temp.unit_state;

\echo "486.2 an Update-only legal unit job from 2025-01-01 refuses the rows for the late, ending and holed legal units and updates the other"
SELECT pg_temp.new_job('import_486_lu_upd', 'legal_unit_job_provided', 'update_only', '2025-01-01',
       ARRAY['tax_ident', 'physical_address_part1']);
INSERT INTO public.import_486_lu_upd_upload (tax_ident, physical_address_part1) VALUES
    ('486000001', 'Storgata 1 C'),
    ('486000002', 'Storgata 2 C'),
    ('486000003', 'Storgata 3 C'),
    ('486000004', 'Storgata 4 C');
CALL worker.process_tasks(p_queue => 'import');
SELECT slug, state, imported_rows, error_count, error FROM public.import_job WHERE slug = 'import_486_lu_upd';
SELECT tax_ident_raw, state, action, errors FROM public.import_486_lu_upd_data ORDER BY row_id;
SELECT * FROM pg_temp.unit_state;

ROLLBACK;
