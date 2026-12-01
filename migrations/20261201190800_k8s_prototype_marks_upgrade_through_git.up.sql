-- Prototype only (feat/k8s-prototype, task 3rpv14): proves an upgrade through
-- Git runs a new migration in the cluster. Never merged to master.
BEGIN;
CREATE TABLE public.k8s_prototype_upgrade (applied_at timestamptz NOT NULL DEFAULT now());
INSERT INTO public.k8s_prototype_upgrade DEFAULT VALUES;
END;
