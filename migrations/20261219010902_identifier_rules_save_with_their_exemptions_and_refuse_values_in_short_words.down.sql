BEGIN;

DROP FUNCTION public.external_ident_type_rule_preview_listed(text, text, text, text, integer);
COMMENT ON FUNCTION public.external_ident_type_rule_preview(text, text, text, text) IS
'The stored values of the type that would fail the proposed rule and have no exemption: what the admin confirms before public.external_ident_type_rule_apply. One set-based statement. Changes nothing. unit_type is NULL for a person''s identifier.';

CREATE OR REPLACE FUNCTION ident_check.mod11_weights_2_7(value text)
 RETURNS ident_check_result
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION ident_check.luhn(value text)
 RETURNS ident_check_result
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION ident_check.mod97_divisible(value text)
 RETURNS ident_check_result
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
AS $function$
    SELECT CASE
        WHEN value !~ '^[0-9]{3,}$' THEN 'must be digits only, at least 3'
        WHEN value::numeric % 97 <> 0 OR right(value, 2) = '00'
            THEN 'the last two digits are not a valid mod 97 key'
    END
$function$;

CREATE OR REPLACE FUNCTION admin.external_ident_rule_sql(ident_type external_ident_type, value_sql text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_function regprocedure;
    v_function_sql text := 'NULL';
    v_expression_sql text := '';
    v_comment text;
BEGIN
    IF ident_type.value_expression IS NULL AND ident_type.check_function IS NULL THEN
        RETURN NULL;
    END IF;
    IF ident_type.value_expression IS NOT NULL THEN
        v_expression_sql := format('WHEN NOT (%1$s ~ %2$L) THEN %3$L',
            value_sql, ident_type.value_expression,
            COALESCE(ident_type.rule_message, ident_type.code || ': does not match ' || ident_type.value_expression));
    END IF;
    IF ident_type.check_function IS NOT NULL THEN
        v_function := admin.ident_check_function_resolve(ident_type.check_function);
        SELECT format('%I.%I', n.nspname, p.proname), obj_description(p.oid, 'pg_proc')
          INTO v_function_sql, v_comment
          FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
         WHERE p.oid = v_function;
        -- A NULL reason (valid) makes the whole concatenation NULL.
        v_function_sql := format('%1$L || (%2$s(%3$s))::text || %4$L',
            ident_type.code || ': ', v_function_sql, value_sql,
            CASE WHEN v_comment IS NULL THEN '' ELSE ' (' || v_comment || ')' END);
    END IF;
    RETURN format('CASE WHEN %1$s IS NULL THEN NULL %2$s ELSE %3$s END', value_sql, v_expression_sql, v_function_sql);
END;
$function$;

CREATE OR REPLACE FUNCTION admin.external_ident_value_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_failing_ident text;
    v_failing_message text;
BEGIN
    -- One set-based check per type with a rule among the written rows; none while no type has a rule.
    FOR v_type IN
        SELECT eit.* FROM public.external_ident_type AS eit
         WHERE (eit.value_expression IS NOT NULL OR eit.check_function IS NOT NULL)
           AND EXISTS (SELECT 1 FROM written_rows AS n WHERE n.type_id = eit.id)
    LOOP
        EXECUTE format($check$
            SELECT n.ident, failure.message
              FROM written_rows AS n
             CROSS JOIN LATERAL (SELECT %s AS message) AS failure
             WHERE n.type_id = $1
               AND failure.message IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                                WHERE ex.type_id = n.type_id AND ex.ident = n.ident)
             LIMIT 1$check$, admin.external_ident_rule_sql(v_type, 'n.ident'))
            INTO v_failing_ident, v_failing_message USING v_type.id;
        IF v_failing_message IS NOT NULL THEN
            RAISE EXCEPTION '%', v_failing_message
                USING ERRCODE = 'check_violation', DETAIL = format('Value: %s', v_failing_ident);
        END IF;
    END LOOP;
    RETURN NULL;
END;
$function$;

DROP FUNCTION public.external_ident_type_save(integer, text, text, text, public.external_ident_shape, text, integer, boolean, boolean, text, text, text, integer, integer[]);
DROP TRIGGER external_ident_exemption_remove_guard ON public.external_ident_exemption;
DROP FUNCTION admin.external_ident_exemption_remove_guard();
DROP FUNCTION public.removal_refusal(public.external_ident_exemption);
DROP FUNCTION public.rule_explanation(public.external_ident_type);
DROP FUNCTION public.ident_check_test(text, text, text, text, text[]);
DROP FUNCTION admin.external_ident_rule_explanation(public.external_ident_type);
CREATE FUNCTION public.ident_check_test(type_code text, value_expression text, rule_message text, check_function text, samples text[])
 RETURNS TABLE(sample text, error text)
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_rule_sql text;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    v_rule_sql := COALESCE(admin.external_ident_rule_sql(v_type, 's.sample'), 'NULL::text');
    RETURN QUERY EXECUTE format(
        'SELECT s.sample, %s FROM unnest($1) WITH ORDINALITY AS s(sample, n) ORDER BY s.n', v_rule_sql)
        USING samples;
END;
$function$;

COMMENT ON FUNCTION public.ident_check_test(text, text, text, text, text[]) IS
'The admin page''s tester: for each sample, the message the proposed rule gives (NULL: passes), from admin.external_ident_rule_sql like import analysis. Changes nothing. The check functions themselves are reached only through this and public.ident_check_function.';
GRANT EXECUTE ON FUNCTION public.ident_check_test(text, text, text, text, text[]) TO authenticated, regular_user, admin_user;

END;
