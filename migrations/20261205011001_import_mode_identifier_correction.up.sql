-- Migration 20261205011001: import mode identifier_correction (6xfw8b)
--
-- Own migration because a new enum value cannot be used in the transaction
-- that adds it; 20261205011002 uses it.
BEGIN;

ALTER TYPE public.import_mode ADD VALUE IF NOT EXISTS 'identifier_correction';

COMMENT ON TYPE public.import_mode IS
'Defines the structural mode of the import, especially relevant for establishments:
- legal_unit: Standard import for legal units. Establishments linked to these are implicitly formal.
- establishment_formal: Establishment is linked to a Legal Unit (typical formal economy).
- establishment_informal: Establishment is linked directly to an Enterprise (typical informal economy).
- generic_unit: For operations that apply to any pre-existing unit type, like statistical variable updates.
- identifier_correction: Changes or removes stored identifiers (public.external_ident) of units that exist, of any unit type. Each row states the stored value it replaces (<code>_existing) and why (notes, added to the unit''s notes). It is how a person settles the identifier mismatches of a failed job (public.import_job_identifier_mismatches), since other imports never change or remove a stored identifier.';

END;
