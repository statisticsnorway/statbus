-- Down Migration 20261203151611: PostgreSQL cannot drop an enum value, so
-- 'identifier_correction' stays; 20261203151612's down migration removes every use of it.
BEGIN;

COMMENT ON TYPE public.import_mode IS
'Defines the structural mode of the import, especially relevant for establishments:
- legal_unit: Standard import for legal units. Establishments linked to these are implicitly formal.
- establishment_formal: Establishment is linked to a Legal Unit (typical formal economy).
- establishment_informal: Establishment is linked directly to an Enterprise (typical informal economy).
- generic_unit: For operations that apply to any pre-existing unit type, like statistical variable updates.';

END;
