BEGIN;

CREATE OR REPLACE FUNCTION ident_check.mod11_weights_2_7(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $mod11_weights_2_7$
    SELECT CASE
        WHEN value !~ '^[0-9]{2,}$' THEN 'must be digits only, at least 2'
        WHEN (SELECT 11 - sum(substr(value, length(value) - position, 1)::int * (2 + (position - 1) % 6)) % 11
                FROM generate_series(1, length(value) - 1) AS position) = 10
            THEN 'no valid check digit exists for the digits before it'
        WHEN (SELECT (11 - sum(substr(value, length(value) - position, 1)::int * (2 + (position - 1) % 6)) % 11) % 11
                FROM generate_series(1, length(value) - 1) AS position) <> right(value, 1)::int
            THEN 'last digit is not a valid check digit'
    END
$mod11_weights_2_7$;
COMMENT ON FUNCTION ident_check.mod11_weights_2_7(text) IS
'Mod 11 with weights 2 to 7: the last digit is a check digit over the digits before it, weighted 2, 3, 4, 5, 6, 7 repeating from the rightmost (3 2 7 6 5 4 3 2 for 8 digits); check = 11 - (sum mod 11), 11 gives 0, 10 means no valid number. Used by the Norwegian organisation number (with ^[0-9]{9}$).';

CREATE OR REPLACE FUNCTION ident_check.luhn(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $luhn$
    SELECT CASE
        WHEN value !~ '^[0-9]{2,}$' THEN 'must be digits only, at least 2'
        WHEN (SELECT sum(CASE WHEN position % 2 = 0
                              THEN (digit * 2) / 10 + (digit * 2) % 10
                              ELSE digit END)
                FROM (SELECT position, substr(reverse(value), position, 1)::int AS digit
                        FROM generate_series(1, length(value)) AS position) AS digits) % 10 <> 0
            THEN 'last digit is not a valid Luhn check digit'
    END
$luhn$;
COMMENT ON FUNCTION ident_check.luhn(text) IS
'Luhn (mod 10): the last digit is a check digit; from the right every second digit is doubled (digits of the product summed) and the total is a multiple of 10. Used by payment card numbers and some national identity numbers.';

END;
