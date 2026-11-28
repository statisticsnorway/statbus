-- Down Migration 20261128225443: remove the clearable-columns declaration, computed column and check (dbmsxy).
BEGIN;

DROP TRIGGER import_job_check_clear_columns ON public.import_job;
DROP FUNCTION admin.import_job_check_clear_columns();
DROP FUNCTION public.clearable_columns(public.import_job);
DROP FUNCTION import.clearable_raw_columns();

END;
