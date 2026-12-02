-- THROWAWAY (task 3rpv14, branch feat/k8s-prototype only, reverted after the
-- gate run): proves the in-cluster upgrader restores the snapshot after a
-- failed migration. It changes data and commits, then fails, so only the
-- restore brings the data back. WHERE true: pg_safeupdate refuses an
-- UPDATE without a WHERE clause.
BEGIN;
UPDATE public.k8s_gate_probe SET v = 'changed by the failing migration' WHERE true;
COMMIT;
DO $$ BEGIN RAISE EXCEPTION 'k8s rollback test: this migration fails on purpose'; END $$;
