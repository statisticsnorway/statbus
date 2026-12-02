BEGIN;

\i test/setup.sql

-- d1jd65: an import row is refused when the unit cannot exist in it or states an event outside it.
-- A unit exists on [GREATEST(valid_from, birth_date), LEAST(valid_until, death_date))
-- (public.unit_existence_from/_until): birth_date is its first day, death_date its first day gone.
-- import.analyse_date_consistency refuses, for legal units and establishments alike:
--   F birth_date >= death_date            the window is empty (equal dates: it never exists)
--   A birth_date > the day analysis starts nothing is received from the future (same day is fine)
--   D death_date > valid_until            the death is after the row (= valid_until ends the row at it)
-- and keeps B (birth_date >= valid_until), E (death_date <= valid_from), the later-year birth error
-- and no message for a birth earlier in valid_from's year. Analysis starts at the transaction's
-- now(), so today and tomorrow are shown as <today> and <tomorrow>.

CALL test.set_user_from_email('test.admin@statbus.org');

\o /dev/null
\set ECHO none
\i samples/norway/getting-started.sql
\o
\set ECHO all

CREATE TEMP TABLE d1jd65_case (ident TEXT, name TEXT, valid_from TEXT, valid_to TEXT, birth_date TEXT, death_date TEXT);
INSERT INTO d1jd65_case VALUES
    ('458000001', 'F born after death',          '2025-01-01', '2025-12-31', '2025-06-01', '2025-03-01'),
    ('458000002', 'F born on death day',         '2025-01-01', '2025-12-31', '2025-03-01', '2025-03-01'),
    ('458000003', 'A born today',                '2026-01-01', 'infinity',   current_date::TEXT, NULL),
    ('458000004', 'A born tomorrow',             '2026-01-01', 'infinity',   (current_date + 1)::TEXT, NULL),
    ('458000005', 'D died within the period',    '2025-01-01', '2025-12-31', NULL, '2025-08-01'),
    ('458000006', 'D died on valid_until',       '2025-01-01', '2025-12-31', NULL, '2026-01-01'),
    ('458000007', 'D died after the period',     '2025-01-01', '2025-12-31', NULL, '2026-12-31'),
    ('458000008', 'B born after the period',     '2025-01-01', '2025-12-31', '2026-01-01', NULL),
    ('458000009', 'E died before the period',    '2025-01-01', '2025-12-31', NULL, '2025-01-01'),
    ('458000010', 'Born a later year',           '2025-01-01', '2025-12-31', '2025-12-31', NULL),
    ('458000011', 'Born later the same year',    '2025-01-01', 'infinity',   '2025-11-01', NULL);
-- Born a later year: valid_from in 2024, birth_date in 2025, inside the period.
UPDATE d1jd65_case SET valid_from = '2024-06-01' WHERE ident = '458000010';

INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_d1jd65_lu', 'Test 458 legal units', 'Test 458 (d1jd65)', 'never'
FROM public.import_definition WHERE slug = 'legal_unit_source_dates';
INSERT INTO public.import_job (definition_id, slug, description, edit_comment, review)
SELECT id, 'import_d1jd65_es', 'Test 458 establishments', 'Test 458 (d1jd65)', 'never'
FROM public.import_definition WHERE slug = 'establishment_without_lu_source_dates';

INSERT INTO public.import_d1jd65_lu_upload (valid_from, valid_to, tax_ident, name, birth_date, death_date)
SELECT valid_from, valid_to, ident, name, birth_date, death_date FROM d1jd65_case ORDER BY ident;
INSERT INTO public.import_d1jd65_es_upload (valid_from, valid_to, tax_ident, name, birth_date, death_date)
SELECT valid_from, valid_to, '8' || substr(ident, 2), name, birth_date, death_date FROM d1jd65_case ORDER BY ident;

CALL worker.process_tasks(p_queue => 'import');

\echo
\echo "458.1 both jobs finish; the F, A (tomorrow), D (after), B, E and later-year rows are skipped"
SELECT slug, state, total_rows, imported_rows, error IS NOT NULL AS has_job_error
FROM public.import_job WHERE slug IN ('import_d1jd65_lu', 'import_d1jd65_es') ORDER BY slug;

\echo "458.2 legal units: each row's state, action and errors, key and message"
SELECT dt.row_id, dt.name_raw, dt.state, dt.action, e.key,
       replace(replace(e.value, (current_date + 1)::TEXT, '<tomorrow>'), current_date::TEXT, '<today>') AS value
FROM public.import_d1jd65_lu_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

\echo "458.3 establishments: each row's state, action and errors, key and message"
SELECT dt.row_id, dt.name_raw, dt.state, dt.action, e.key,
       replace(replace(e.value, (current_date + 1)::TEXT, '<tomorrow>'), current_date::TEXT, '<today>') AS value
FROM public.import_d1jd65_es_data AS dt
LEFT JOIN LATERAL jsonb_each_text(dt.errors) AS e(key, value) ON TRUE
ORDER BY dt.row_id, e.key;

ROLLBACK;
