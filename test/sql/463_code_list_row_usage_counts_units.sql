BEGIN;

\i test/setup.sql

-- 1j6hhw: the admin code-list editors refuse to delete a custom row still in use and say how
-- many units use it. public.code_list_row_usage counts distinct units: a legal unit with three
-- periods that all carry the custom status is one legal unit.

INSERT INTO public.status (code, name, assigned_by_default, used_for_counting, priority, enabled, custom)
VALUES ('dormant', 'Dormant', false, true, 30, true, true),
       ('spare', 'Spare', false, true, 31, true, true);

WITH e AS (
    INSERT INTO public.enterprise (short_name, edit_by_user_id)
    SELECT 'Three periods', id FROM auth.user WHERE email = 'test.admin@statbus.org'
    RETURNING id, edit_by_user_id
)
INSERT INTO public.legal_unit (id, valid_from, valid_until, enterprise_id, primary_for_enterprise, name, status_id, edit_by_user_id)
SELECT 9001, p.valid_from, p.valid_until, e.id, true, p.name,
       (SELECT id FROM public.status WHERE code = 'dormant'), e.edit_by_user_id
  FROM e,
       (VALUES ('2024-01-01'::date, '2025-01-01'::date, 'Three periods AS'),
               ('2025-01-01', '2026-01-01', 'Three periods AS renamed'),
               ('2026-01-01', 'infinity', 'Three periods AS again')) AS p(valid_from, valid_until, name);

-- The unit has three periods.
SELECT id, valid_from, valid_until, name
  FROM public.legal_unit WHERE id = 9001 ORDER BY valid_from;

CALL test.set_user_from_email('test.admin@statbus.org');

-- The status in use counts one legal unit; the unused one counts nothing.
SELECT s.code, u.table_name, u.uses
  FROM public.status AS s
  CROSS JOIN LATERAL public.code_list_row_usage('public.status', s.id) AS u
 WHERE s.code IN ('dormant', 'spare')
 ORDER BY s.code, u.table_name;

SELECT count(*) AS spare_uses
  FROM public.code_list_row_usage('public.status', (SELECT id FROM public.status WHERE code = 'spare'));

RESET ROLE;

ROLLBACK;
