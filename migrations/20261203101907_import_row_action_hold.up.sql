-- Migration 20261203101907: import row action hold (yzga6e)
--
-- Own migration because a new enum value cannot be used in the transaction
-- that adds it; 20261203101908 uses it.
BEGIN;

ALTER TYPE public.import_row_action_type ADD VALUE IF NOT EXISTS 'hold';

COMMENT ON TYPE public.import_row_action_type IS
'Specifies the intended action for an import data row after analysis:
- use: The row has passed analysis and is ready for processing. The specific DML operation (INSERT/UPDATE/REPLACE) will be determined by sql_saga.temporal_merge based on the founding_row_id.
- skip: Do not process this row further due to strategy mismatch or errors.
- hold: The review held the row back: the job was approved for its OK rows only (public.import_job.approved_rows ok) and the row has a warning. It has no error, keeps state analysed and its warnings, and is settled for its job: it is not processed, and the job finishes without it. It can be fixed and loaded again in a new job. public.import_job.held_back_warning_row_count counts these rows.';

END;
