-- THROWAWAY (task 3rpv14, branch feat/k8s-prototype only, reverted in the next
-- commit): proves the in-cluster upgrader rolls back a failed migration. It
-- changes data first, then fails, so the rollback must restore the snapshot.
BEGIN;
UPDATE public.k8s_gate_probe SET v = 'changed by the failing migration';
COMMIT;
DO $$ BEGIN RAISE EXCEPTION 'k8s rollback test: this migration fails on purpose'; END $$;
