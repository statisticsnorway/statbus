-- Down Migration 20261203101907: PostgreSQL cannot drop an enum value, so
-- 'hold' stays; 20261203101908's down migration removes every use of it.
BEGIN;

COMMENT ON TYPE public.import_row_action_type IS
'Specifies the intended action for an import data row after analysis:
- use: The row has passed analysis and is ready for processing. The specific DML operation (INSERT/UPDATE/REPLACE) will be determined by sql_saga.temporal_merge based on the founding_row_id.
- skip: Do not process this row further due to strategy mismatch or errors.';

END;
