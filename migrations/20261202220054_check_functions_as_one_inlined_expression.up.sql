-- Check functions as one inlined expression (4h2hht follow-up): a scalar subquery (generate_series
-- with sum) keeps the planner from inlining a SQL function, which made mod 11 over a million values
-- take about a minute. Each digit position is now spelled out, up to the longest supported value,
-- so the function body is one expression the planner inlines into import analysis.
BEGIN;

CREATE OR REPLACE FUNCTION ident_check.mod11_weights_2_7(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $mod11_weights_2_7$
    SELECT CASE
        WHEN value !~ '^[0-9]{2,18}$' THEN 'must be 2 to 18 digits'
        WHEN 11 - (2 * COALESCE(NULLIF(substr(value, length(value) - 1, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 2, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 3, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 4, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 5, 1), '')::int, 0)
                 + 7 * COALESCE(NULLIF(substr(value, length(value) - 6, 1), '')::int, 0)
                 + 2 * COALESCE(NULLIF(substr(value, length(value) - 7, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 8, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 9, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 10, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 11, 1), '')::int, 0)
                 + 7 * COALESCE(NULLIF(substr(value, length(value) - 12, 1), '')::int, 0)
                 + 2 * COALESCE(NULLIF(substr(value, length(value) - 13, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 14, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 15, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 16, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 17, 1), '')::int, 0)) % 11 = 10
            THEN 'no valid check digit exists for the digits before it'
        WHEN (11 - (2 * COALESCE(NULLIF(substr(value, length(value) - 1, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 2, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 3, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 4, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 5, 1), '')::int, 0)
                 + 7 * COALESCE(NULLIF(substr(value, length(value) - 6, 1), '')::int, 0)
                 + 2 * COALESCE(NULLIF(substr(value, length(value) - 7, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 8, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 9, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 10, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 11, 1), '')::int, 0)
                 + 7 * COALESCE(NULLIF(substr(value, length(value) - 12, 1), '')::int, 0)
                 + 2 * COALESCE(NULLIF(substr(value, length(value) - 13, 1), '')::int, 0)
                 + 3 * COALESCE(NULLIF(substr(value, length(value) - 14, 1), '')::int, 0)
                 + 4 * COALESCE(NULLIF(substr(value, length(value) - 15, 1), '')::int, 0)
                 + 5 * COALESCE(NULLIF(substr(value, length(value) - 16, 1), '')::int, 0)
                 + 6 * COALESCE(NULLIF(substr(value, length(value) - 17, 1), '')::int, 0)) % 11) % 11 <> right(value, 1)::int
            THEN 'last digit is not a valid check digit'
    END
$mod11_weights_2_7$;
COMMENT ON FUNCTION ident_check.mod11_weights_2_7(text) IS
'Mod 11 with weights 2 to 7: 2 to 18 digits, the last a check digit over the digits before it, weighted 2, 3, 4, 5, 6, 7 repeating from the rightmost (3 2 7 6 5 4 3 2 for 8 digits); check = 11 - (sum mod 11), 11 gives 0, 10 means no valid number. Used by the Norwegian organisation number (with ^[0-9]{9}$).';

CREATE OR REPLACE FUNCTION ident_check.luhn(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $luhn$
    SELECT CASE
        WHEN value !~ '^[0-9]{2,19}$' THEN 'must be 2 to 19 digits'
        WHEN (COALESCE(NULLIF(substr(value, length(value) - 0, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 1, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 2, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 3, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 4, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 5, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 6, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 7, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 8, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 9, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 10, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 11, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 12, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 13, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 14, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 15, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 16, 1), '')::int, 0)
                 + substr('0246813579', COALESCE(NULLIF(substr(value, length(value) - 17, 1), '')::int, 0) + 1, 1)::int
                 + COALESCE(NULLIF(substr(value, length(value) - 18, 1), '')::int, 0)) % 10 <> 0
            THEN 'last digit is not a valid Luhn check digit'
    END
$luhn$;
COMMENT ON FUNCTION ident_check.luhn(text) IS
'Luhn (mod 10): 2 to 19 digits, the last a check digit; from the right every second digit is doubled (digits of the product summed) and the total is a multiple of 10. Used by payment card numbers and some national identity numbers.';

END;
