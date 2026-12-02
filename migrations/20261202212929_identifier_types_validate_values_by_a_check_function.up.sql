-- Migration 20261202212929: identifier types validate values by a check function
--
-- A check function is (value text) RETURNS public.ident_check_result, in any schema: null when
-- the value is valid, what is wrong with it when not. Its COMMENT ON FUNCTION says what the
-- check is. Like a trigger function (RETURNS trigger), the return type marks it: the admin page
-- lists every such function, and an identifier type chooses one by name
-- (external_ident_type.check_function). StatBus ships its own in schema ident_check.
--
-- admin.external_ident_rule_sql is the one definition of a type's rule (expression, then
-- check function) as SQL over a value; import analysis, the guards, the preview and the
-- single-value function public.external_ident_value_error all build on it.
BEGIN;

CREATE DOMAIN public.ident_check_result AS text;
COMMENT ON DOMAIN public.ident_check_result IS
'The return type that marks a check function for identifier values: (value text) RETURNS public.ident_check_result, NULL when the value is valid, otherwise what is wrong with this value. Write it as one SQL expression, LANGUAGE sql IMMUTABLE PARALLEL SAFE, so import analysis inlines it into a set-based statement. Its COMMENT ON FUNCTION says what the check is. Listed by public.ident_check_function and chosen per type in external_ident_type.check_function.';

CREATE SCHEMA ident_check;
COMMENT ON SCHEMA ident_check IS
'Check functions for identifier values (see public.ident_check_result). StatBus ships its own here, and an installation adds its own here: migrations replace only the shipped functions by name and public.reset leaves the schema alone. The schema is not exposed through PostgREST; the admin page reaches the functions through public.ident_check_function and public.ident_check_test.';
GRANT USAGE ON SCHEMA ident_check TO authenticated, regular_user, admin_user;
ALTER DEFAULT PRIVILEGES IN SCHEMA ident_check GRANT EXECUTE ON FUNCTIONS TO authenticated, regular_user, admin_user;

-- Shipped check functions are named after their algorithm; the type's regular expression
-- (external_ident_type.value_expression) chooses the length and format.
CREATE FUNCTION ident_check.mod11_weights_2_7(value text)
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

CREATE FUNCTION ident_check.luhn(value text)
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

CREATE FUNCTION ident_check.mod97_divisible(value text)
RETURNS public.ident_check_result
LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $mod97_divisible$
    SELECT CASE
        WHEN value !~ '^[0-9]{3,}$' THEN 'must be digits only, at least 3'
        WHEN value::numeric % 97 <> 0 OR right(value, 2) = '00'
            THEN 'the last two digits are not a valid mod 97 key'
    END
$mod97_divisible$;
COMMENT ON FUNCTION ident_check.mod97_divisible(text) IS
'Mod 97, divisible: the whole number is a multiple of 97 and its last two digits (the key, 97 minus the remainder of the rest times 100) are not 00. Used by the Moroccan ICE (with ^[0-9]{15}$: 9 digits for the legal unit, 4 for the establishment, 2 for the key).';

GRANT EXECUTE ON FUNCTION ident_check.mod11_weights_2_7(text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION ident_check.luhn(text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION ident_check.mod97_divisible(text) TO authenticated, regular_user, admin_user;

CREATE VIEW public.ident_check_function
WITH (security_invoker = on) AS
SELECT format('%I.%I', n.nspname, p.proname) AS name,
       obj_description(p.oid, 'pg_proc') AS description
  FROM pg_catalog.pg_proc AS p
  JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
 WHERE p.prorettype = 'public.ident_check_result'::regtype
   AND p.pronargs = 1
   AND p.proargtypes[0] = 'text'::regtype
 ORDER BY 1;
COMMENT ON VIEW public.ident_check_function IS
'Every check function an identifier type can choose: (value text) RETURNS public.ident_check_result, in any schema, with its COMMENT ON FUNCTION as description.';
GRANT SELECT ON public.ident_check_function TO authenticated, regular_user, admin_user;

ALTER TABLE public.external_ident_type
    ADD COLUMN check_function text,
    DROP CONSTRAINT external_ident_type_value_expression_regular_only,
    DROP CONSTRAINT external_ident_type_rule_since_with_rule,
    ADD CONSTRAINT external_ident_type_rule_regular_only
        CHECK ((value_expression IS NULL AND check_function IS NULL) OR shape = 'regular'),
    ADD CONSTRAINT external_ident_type_rule_since_with_rule
        CHECK ((value_expression IS NULL AND check_function IS NULL) = (rule_since IS NULL));
COMMENT ON COLUMN public.external_ident_type.check_function IS
'The check function every value of this type must also pass, after value_expression: the schema-qualified name of a function (value text) RETURNS public.ident_check_result, listed by public.ident_check_function. Stored by name, so a dropped function gives a clear error naming it. NULL: no check function runs.';
COMMENT ON COLUMN public.external_ident_type.rule_since IS
'When value_expression or check_function last changed, set by admin.external_ident_type_rule_guard.';

-- The chosen check function, resolved by name; raises when it is missing or not a check function.
CREATE FUNCTION admin.ident_check_function_resolve(function_name text)
RETURNS regprocedure
LANGUAGE plpgsql STABLE
AS $ident_check_function_resolve$
DECLARE
    v_function regprocedure;
BEGIN
    v_function := to_regprocedure(function_name || '(text)');
    IF v_function IS NULL THEN
        RAISE EXCEPTION 'Check function % does not exist: a check function is (value text) RETURNS public.ident_check_result', function_name
            USING ERRCODE = 'undefined_function';
    END IF;
    IF (SELECT p.prorettype FROM pg_catalog.pg_proc AS p WHERE p.oid = v_function) <> 'public.ident_check_result'::regtype THEN
        RAISE EXCEPTION 'Function % is not a check function: it must return public.ident_check_result', function_name
            USING ERRCODE = 'wrong_object_type';
    END IF;
    RETURN v_function;
END;
$ident_check_function_resolve$;
COMMENT ON FUNCTION admin.ident_check_function_resolve(text) IS
'The check function named by external_ident_type.check_function; raises naming it when it is missing or does not return public.ident_check_result.';

-- The one definition of a type's rule, as SQL over the value expression value_sql: NULL when no
-- rule, else an expression giving NULL for a valid value and the message otherwise.
CREATE FUNCTION admin.external_ident_rule_sql(ident_type public.external_ident_type, value_sql text)
RETURNS text
LANGUAGE plpgsql STABLE
AS $external_ident_rule_sql$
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
$external_ident_rule_sql$;
COMMENT ON FUNCTION admin.external_ident_rule_sql(public.external_ident_type, text) IS
'The type''s rule as one SQL expression over value_sql, for inlining into a set-based statement: NULL for a valid value, otherwise the message. The regular expression first (its message is rule_message or generated), then the check function (its message is the code, the returned reason and the function''s comment). NULL when the type has no rule.';

DROP FUNCTION public.external_ident_value_error(public.external_ident_type, text);
CREATE FUNCTION public.external_ident_value_error(ident_type public.external_ident_type, value text)
RETURNS text
LANGUAGE plpgsql STABLE
AS $external_ident_value_error$
DECLARE
    v_rule_sql text := admin.external_ident_rule_sql(ident_type, '$1');
    v_error text;
BEGIN
    IF v_rule_sql IS NULL OR value IS NULL THEN
        RETURN NULL;
    END IF;
    EXECUTE 'SELECT ' || v_rule_sql INTO v_error USING value;
    RETURN v_error;
END;
$external_ident_value_error$;
COMMENT ON FUNCTION public.external_ident_value_error(public.external_ident_type, text) IS
'NULL when one value passes the type''s rule (admin.external_ident_rule_sql), otherwise the message. For single values; set-based work inlines admin.external_ident_rule_sql instead. Exemptions are not considered here: they belong to stored values, see public.external_ident_exemption.';

-- Why a stored identifier fails its type's rule, as a computed field for REST pages of rows.
CREATE FUNCTION public.value_error(external_ident public.external_ident)
RETURNS text
LANGUAGE sql STABLE
AS $value_error$
    SELECT public.external_ident_value_error(t, external_ident.ident)
      FROM public.external_ident_type AS t
     WHERE t.id = external_ident.type_id
$value_error$;
COMMENT ON FUNCTION public.value_error(public.external_ident) IS
'Computed field: why this stored identifier fails its type''s rule, NULL when it passes. Shown also for an exempted value (public.external_ident_exemption). One call per row: for pages of rows, not bulk.';

DROP FUNCTION public.external_ident_type_rule_apply(text, text, text, integer);
DROP FUNCTION public.external_ident_type_rule_preview(text, text, text);
DROP FUNCTION public.external_ident_type_rule_test(text, text, text, text[]);
DROP FUNCTION public.external_ident_type_with_rule(text, text, text);

CREATE FUNCTION public.external_ident_type_with_rule(
    type_code text, value_expression text, rule_message text, check_function text)
RETURNS public.external_ident_type
LANGUAGE plpgsql STABLE
AS $external_ident_type_with_rule$
DECLARE
    v_type public.external_ident_type;
BEGIN
    SELECT * INTO v_type FROM public.external_ident_type AS t WHERE t.code = type_code;
    IF NOT FOUND THEN
        -- A type not created yet: the rule is tested on its own.
        v_type.code := type_code;
        v_type.shape := 'regular';
    END IF;
    v_type.value_expression := NULLIF(value_expression, '');
    v_type.rule_message := NULLIF(rule_message, '');
    v_type.check_function := NULLIF(check_function, '');
    PERFORM admin.external_ident_type_check_expression(v_type.value_expression);
    IF v_type.check_function IS NOT NULL THEN
        PERFORM admin.ident_check_function_resolve(v_type.check_function);
    END IF;
    RETURN v_type;
END;
$external_ident_type_with_rule$;
COMMENT ON FUNCTION public.external_ident_type_with_rule(text, text, text, text) IS
'The identifier type row with a proposed rule in place, for testing and previewing the rule. Raises when the expression is not a valid PostgreSQL regular expression or the check function is not one.';

CREATE FUNCTION public.ident_check_test(
    type_code text, value_expression text, rule_message text, check_function text, samples text[])
RETURNS TABLE (sample text, error text)
LANGUAGE plpgsql STABLE
AS $ident_check_test$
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
$ident_check_test$;
COMMENT ON FUNCTION public.ident_check_test(text, text, text, text, text[]) IS
'The admin page''s tester: for each sample, the message the proposed rule gives (NULL: passes), from admin.external_ident_rule_sql like import analysis. Changes nothing. The check functions themselves are reached only through this and public.ident_check_function.';

CREATE FUNCTION public.external_ident_type_rule_preview(
    type_code text, value_expression text, rule_message text DEFAULT NULL, check_function text DEFAULT NULL)
RETURNS TABLE (external_ident_id integer, ident text, unit_type public.statistical_unit_type, unit_id integer, error text)
LANGUAGE plpgsql STABLE
AS $external_ident_type_rule_preview$
DECLARE
    v_type public.external_ident_type;
    v_rule_sql text;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    v_rule_sql := admin.external_ident_rule_sql(v_type, 'ei.ident');
    IF v_rule_sql IS NULL OR v_type.id IS NULL THEN
        RETURN;
    END IF;
    RETURN QUERY EXECUTE format($preview$
    SELECT ei.id, ei.ident::text,
           CASE WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.legal_unit_id IS NOT NULL THEN 'legal_unit'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power_group'
           END::public.statistical_unit_type,
           COALESCE(ei.establishment_id, ei.legal_unit_id, ei.enterprise_id, ei.power_group_id, ei.person_id),
           failure.message
      FROM public.external_ident AS ei
     CROSS JOIN LATERAL (SELECT %1$s AS message) AS failure
     WHERE ei.type_id = $1
       AND failure.message IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                        WHERE ex.type_id = ei.type_id AND ex.ident = ei.ident)
     ORDER BY ei.ident, ei.id$preview$, v_rule_sql)
    USING v_type.id;
END;
$external_ident_type_rule_preview$;
COMMENT ON FUNCTION public.external_ident_type_rule_preview(text, text, text, text) IS
'The stored values of the type that would fail the proposed rule and have no exemption: what the admin confirms before public.external_ident_type_rule_apply. One set-based statement. Changes nothing. unit_type is NULL for a person''s identifier.';

CREATE FUNCTION public.external_ident_type_rule_apply(
    type_code text, value_expression text, rule_message text, check_function text, confirmed_count integer)
RETURNS integer
LANGUAGE plpgsql
AS $external_ident_type_rule_apply$
DECLARE
    v_type public.external_ident_type;
    v_failing_count integer;
BEGIN
    v_type := public.external_ident_type_with_rule(type_code, value_expression, rule_message, check_function);
    IF v_type.id IS NULL THEN
        RAISE EXCEPTION 'No identifier type with code %', type_code;
    END IF;
    -- No identifier is written between counting the failing values and setting the rule.
    LOCK TABLE public.external_ident IN SHARE ROW EXCLUSIVE MODE;

    CREATE TEMP TABLE external_ident_rule_failing ON COMMIT DROP AS
    SELECT DISTINCT p.ident
      FROM public.external_ident_type_rule_preview(type_code, value_expression, rule_message, check_function) AS p;
    SELECT count(*) INTO v_failing_count FROM external_ident_rule_failing;
    IF v_failing_count IS DISTINCT FROM confirmed_count THEN
        RAISE EXCEPTION '% stored values of % fail the rule, but % were confirmed: review them again',
            v_failing_count, type_code, confirmed_count
            USING ERRCODE = 'serialization_failure';
    END IF;

    INSERT INTO public.external_ident_exemption (type_id, ident, reason)
    SELECT v_type.id, f.ident, format('present before the rule of %s', to_char(current_date, 'YYYY-MM-DD'))
      FROM external_ident_rule_failing AS f;
    DROP TABLE external_ident_rule_failing;

    UPDATE public.external_ident_type AS t
       SET value_expression = v_type.value_expression,
           rule_message = v_type.rule_message,
           check_function = v_type.check_function
     WHERE t.id = v_type.id;
    RETURN v_failing_count;
END;
$external_ident_type_rule_apply$;
COMMENT ON FUNCTION public.external_ident_type_rule_apply(text, text, text, text, integer) IS
'Sets the type''s rule: expression, message and check function (empty or NULL removes each). The distinct stored values that fail it are exempted with the reason ''present before the rule of <date>''. confirmed_count is the number of values the admin saw in public.external_ident_type_rule_preview; a different count refuses, so nothing is exempted unseen. Returns the number of exemptions recorded.';

CREATE OR REPLACE FUNCTION admin.external_ident_type_rule_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $external_ident_type_rule_guard$
DECLARE
    v_failing record;
    v_rule_sql text;
BEGIN
    NEW.value_expression := NULLIF(NEW.value_expression, '');
    NEW.rule_message := NULLIF(NEW.rule_message, '');
    NEW.check_function := NULLIF(NEW.check_function, '');
    PERFORM admin.external_ident_type_check_expression(NEW.value_expression);
    IF NEW.check_function IS NOT NULL THEN
        -- Stored in one spelling, schema-qualified, as public.ident_check_function lists it.
        SELECT format('%I.%I', n.nspname, p.proname) INTO NEW.check_function
          FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
         WHERE p.oid = admin.ident_check_function_resolve(NEW.check_function);
    END IF;
    IF NEW.value_expression IS NULL AND NEW.check_function IS NULL THEN
        NEW.rule_since := NULL;
        RETURN NEW;
    END IF;
    IF TG_OP = 'INSERT'
       OR NEW.value_expression IS DISTINCT FROM OLD.value_expression
       OR NEW.check_function IS DISTINCT FROM OLD.check_function THEN
        NEW.rule_since := statement_timestamp();
    END IF;
    IF TG_OP = 'UPDATE' AND (NEW.value_expression IS DISTINCT FROM OLD.value_expression
                             OR NEW.check_function IS DISTINCT FROM OLD.check_function) THEN
        v_rule_sql := admin.external_ident_rule_sql(NEW, 'ei.ident');
        EXECUTE format($count$
            SELECT count(*) AS n, min(ei.ident) AS example
              FROM public.external_ident AS ei
             WHERE ei.type_id = $1
               AND (%s) IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM public.external_ident_exemption AS ex
                                WHERE ex.type_id = ei.type_id AND ex.ident = ei.ident)$count$, v_rule_sql)
            INTO v_failing USING NEW.id;
        IF v_failing.n > 0 THEN
            RAISE EXCEPTION '% stored values of % fail the rule, e.g. %', v_failing.n, NEW.code, v_failing.example
                USING ERRCODE = 'check_violation',
                      HINT = 'Review them with public.external_ident_type_rule_preview and confirm with public.external_ident_type_rule_apply.';
        END IF;
    END IF;
    RETURN NEW;
END;
$external_ident_type_rule_guard$;

DROP TRIGGER external_ident_type_rule_guard ON public.external_ident_type;
CREATE TRIGGER external_ident_type_rule_guard
BEFORE INSERT OR UPDATE OF value_expression, rule_message, check_function ON public.external_ident_type
FOR EACH ROW EXECUTE FUNCTION admin.external_ident_type_rule_guard();

CREATE OR REPLACE FUNCTION admin.external_ident_value_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $external_ident_value_guard$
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
$external_ident_value_guard$;

GRANT EXECUTE ON FUNCTION admin.ident_check_function_resolve(text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION admin.external_ident_rule_sql(public.external_ident_type, text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION public.external_ident_value_error(public.external_ident_type, text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION public.value_error(public.external_ident) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION public.external_ident_type_with_rule(text, text, text, text) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION public.ident_check_test(text, text, text, text, text[]) TO authenticated, regular_user, admin_user;
GRANT EXECUTE ON FUNCTION public.external_ident_type_rule_preview(text, text, text, text) TO admin_user;
GRANT EXECUTE ON FUNCTION public.external_ident_type_rule_apply(text, text, text, text, integer) TO admin_user;

CREATE OR REPLACE PROCEDURE import.analyse_external_idents(IN p_job_id integer, IN p_batch_seq integer, IN p_step_code text)
 LANGUAGE plpgsql
AS $procedure$
DECLARE
    v_job public.import_job;
    v_step public.import_step;
    v_snapshot JSONB;
    v_data_table_name TEXT;
    v_relevant_row_ids INTEGER[]; -- For holistic execution
    v_ident_data_cols JSONB;
    v_col_rec RECORD;
    v_sql TEXT;
    v_update_count INT := 0;
    v_error_count INT := 0;
    v_skipped_update_count INT := 0;
    v_unpivot_sql TEXT;
    v_add_separator BOOLEAN;
    v_error_row_ids INTEGER[] := ARRAY[]::INTEGER[];
    v_error_keys_to_clear_arr TEXT[]; -- Will be populated dynamically
    v_has_lu_id_col BOOLEAN := FALSE;
    v_has_est_id_col BOOLEAN := FALSE;
    v_set_clause TEXT;
    v_strategy public.import_strategy;
    v_job_mode public.import_mode;
    -- Hierarchical processing variables
    v_hier_type RECORD;
    v_hier_unpivot_sql TEXT;
    v_labels_array TEXT[];
    v_label TEXT;
    v_label_index INT;
    v_unique_units BOOLEAN;
    v_hier_select_cols TEXT;
    v_hier_concat_expr TEXT;
    v_hier_validation_expr TEXT;
    v_hier_allornone_check TEXT;
    v_path_col_name TEXT;
    v_rule_type public.external_ident_type;
BEGIN
    -- Clean up any lingering temp tables from a previous failed run in this session,
    -- using to_regclass to avoid noisy NOTICEs if the tables don't exist.
    IF to_regclass('pg_temp.temp_relevant_rows') IS NOT NULL THEN DROP TABLE temp_relevant_rows; END IF;
    IF to_regclass('pg_temp.temp_unpivoted_idents') IS NOT NULL THEN DROP TABLE temp_unpivoted_idents; END IF;
    IF to_regclass('pg_temp.temp_batch_analysis') IS NOT NULL THEN DROP TABLE temp_batch_analysis; END IF;
    IF to_regclass('pg_temp.temp_propagated_errors') IS NOT NULL THEN DROP TABLE temp_propagated_errors; END IF;
    IF to_regclass('pg_temp.temp_entity_signatures') IS NOT NULL THEN DROP TABLE temp_entity_signatures; END IF;
    IF to_regclass('pg_temp.temp_raw_unpivoted_idents') IS NOT NULL THEN DROP TABLE temp_raw_unpivoted_idents; END IF;
    IF to_regclass('pg_temp.temp_hierarchical_validation') IS NOT NULL THEN DROP TABLE temp_hierarchical_validation; END IF;

    -- This is a HOLISTIC procedure. It is called once and processes all relevant rows for this step.
    -- The p_batch_seq parameter is ignored (it will be NULL).
    RAISE DEBUG '[Job %] analyse_external_idents (Holistic): Starting analysis for batch_seq %.', p_job_id, p_batch_seq;

    -- FUNDAMENTAL ALGORITHM IMPROVEMENT: Set optimal settings for external_idents processing
    PERFORM admin.set_optimal_external_idents_settings();

    -- Get job details and snapshot
    SELECT * INTO v_job FROM public.import_job WHERE id = p_job_id;
    v_data_table_name := v_job.data_table_name;
    -- Which units the job may touch: the job's own choice (public.import_job.strategy).
    v_strategy := v_job.strategy;
    v_job_mode := (v_job.definition_snapshot->'import_definition'->>'mode')::public.import_mode;

    -- Resolve unique_units: job column > definition snapshot > safe default
    v_unique_units := COALESCE(
        v_job.unique_units,
        (v_job.definition_snapshot->'import_definition'->>'unique_units')::boolean,
        TRUE  -- safe default
    );
    RAISE DEBUG '[Job %] analyse_external_idents: unique_units=%', p_job_id, v_unique_units;

    -- Find the target step details from the snapshot
    SELECT * INTO v_step FROM jsonb_populate_recordset(NULL::public.import_step, v_job.definition_snapshot->'import_step_list') WHERE code = 'external_idents';
    IF NOT FOUND THEN
        RAISE EXCEPTION '[Job %] external_idents target not found in snapshot', p_job_id;
    END IF;

    -- Holistic execution: materialize actionable rows for this step to avoid giant in-memory arrays.
    CREATE TEMP TABLE temp_relevant_rows (data_row_id INTEGER PRIMARY KEY) ON COMMIT DROP;
    v_sql := format($$INSERT INTO temp_relevant_rows
                    SELECT row_id FROM public.%1$I
                    WHERE action IS DISTINCT FROM 'skip' AND last_completed_priority < %2$L$$,
                   v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_external_idents: Materializing actionable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    v_sql := 'SELECT COUNT(*) FROM temp_relevant_rows';
    RAISE DEBUG '[Job %] analyse_external_idents: Counting actionable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_update_count;

    RAISE DEBUG '[Job %] analyse_external_idents: Holistic execution. Found % actionable rows to process for this step.',
        p_job_id, COALESCE(v_update_count, 0);

    IF COALESCE(v_update_count, 0) = 0 THEN
        RAISE DEBUG '[Job %] analyse_external_idents: No actionable rows to process.', p_job_id;
        -- Even if no rows are actionable, we MUST advance the priority for all rows pending this step to prevent an infinite loop.
        v_sql := format($$
            UPDATE public.%1$I dt SET
                last_completed_priority = %2$L
            WHERE dt.last_completed_priority < %2$L;
        $$, v_data_table_name, v_step.priority);
        RAISE DEBUG '[Job %] analyse_external_idents: Advancing priority for all pending rows to prevent loop. SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        RETURN;
    END IF;

    -- Check for existence of key columns in the _data table
    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = v_data_table_name AND column_name = 'legal_unit_id'
    ) INTO v_has_lu_id_col;
    RAISE DEBUG '[Job %] Data table % has legal_unit_id column: %', p_job_id, v_data_table_name, v_has_lu_id_col;

    SELECT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = v_data_table_name AND column_name = 'establishment_id'
    ) INTO v_has_est_id_col;
    RAISE DEBUG '[Job %] Data table % has establishment_id column: %', p_job_id, v_data_table_name, v_has_est_id_col;

    v_ident_data_cols := v_job.definition_snapshot->'import_data_column_list';

    IF v_ident_data_cols IS NULL OR jsonb_typeof(v_ident_data_cols) != 'array' THEN
        RAISE EXCEPTION '[Job %] Failed to load valid import_data_column_list from definition_snapshot', p_job_id;
    END IF;

    -- Filter data columns relevant to this step (both source_input and internal)
    SELECT jsonb_agg(value) INTO v_ident_data_cols
    FROM jsonb_array_elements(v_ident_data_cols) value
    WHERE (value->>'step_id')::int = v_step.id
      AND value->>'purpose' IN ('source_input', 'internal');

    IF v_ident_data_cols IS NULL OR jsonb_array_length(v_ident_data_cols) = 0 THEN
         RAISE DEBUG '[Job %] analyse_external_idents: No external ident data columns found in snapshot for step %. Skipping analysis.', p_job_id, v_step.id;
         v_sql := format($$UPDATE public.%1$I dt SET last_completed_priority = %2$L WHERE EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id)$$,
                        v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
         RAISE DEBUG '[Job %] analyse_external_idents: Updating last_completed_priority for skipped rows (no columns) with SQL: %', p_job_id, v_sql;
         EXECUTE v_sql;
         RETURN;
    END IF;

    -- Build the list of error keys to clear, including all source_input columns for this step and general keys
    SELECT array_agg(value->>'column_name') INTO v_error_keys_to_clear_arr
    FROM jsonb_array_elements(v_ident_data_cols) value
    WHERE value->>'column_name' IS NOT NULL AND value->>'purpose' = 'source_input';

    v_error_keys_to_clear_arr := COALESCE(v_error_keys_to_clear_arr, ARRAY[]::TEXT[]) || ARRAY[
        'missing_identifier_value',
        'unknown_identifier_type',
        'inconsistent_legal_unit',
        'inconsistent_establishment',
        'ambiguous_unit_type',
        'invalid_hierarchical_characters',
        'hierarchical_depth_mismatch',
        'missing_hierarchical_components',
        'hierarchical_incomplete',
        'strategy_mismatch'
    ];
    SELECT array_agg(DISTINCT e) INTO v_error_keys_to_clear_arr FROM unnest(v_error_keys_to_clear_arr) e;
    RAISE DEBUG '[Job %] analyse_external_idents: Error keys to clear for this step: %', p_job_id, v_error_keys_to_clear_arr;

    -- Step 1: Unpivot provided identifiers and lookup existing units
    CREATE TEMP TABLE temp_unpivoted_idents (
        data_row_id INTEGER,
        ident_type_code TEXT,
        source_ident_code TEXT, -- The code/column name from the _data table e.g. 'tax_ident' or 'admin_statistical_path'
        ident_value TEXT,       -- For regular idents: the text value. For hierarchical: the ltree path as text
        ident_type_id INT,      -- Resolved ID from external_ident_type, NULL if source_ident_code is unknown
        resolved_lu_id INT,
        resolved_est_id INT,
        is_cross_type_conflict BOOLEAN,
        conflicting_unit_jsonb JSONB,
        conflicting_est_is_formal BOOLEAN DEFAULT FALSE,
        is_hierarchical BOOLEAN DEFAULT FALSE  -- Flag to distinguish hierarchical from regular
    ) ON COMMIT DROP;

    -- Create a temp table for the raw, unpivoted identifiers first.
    CREATE TEMP TABLE temp_raw_unpivoted_idents (
        data_row_id INT,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        is_hierarchical BOOLEAN DEFAULT FALSE
    ) ON COMMIT DROP;

    -- ============================================================================
    -- Step 1a: Process REGULAR identifiers (single column per type)
    -- ============================================================================
    v_unpivot_sql := '';
    v_add_separator := FALSE;

    -- For regular external_idents step, the import_data_column.column_name is the raw source column (e.g., tax_ident_raw).
    -- We only process columns that correspond to REGULAR external_ident_types
    FOR v_col_rec IN
        SELECT
            value->>'column_name' as raw_column_name,
            replace(value->>'column_name', '_raw', '') as ident_code
        FROM jsonb_array_elements(v_ident_data_cols) value
        WHERE value->>'purpose' = 'source_input'
          AND value->>'column_name' LIKE '%_raw'
          -- Only include if this corresponds to a REGULAR external_ident_type
          AND EXISTS (
              SELECT 1 FROM public.external_ident_type_enabled eit
              WHERE eit.code = replace(value->>'column_name', '_raw', '')
                AND eit.shape = 'regular'
          )
    LOOP
        IF v_col_rec.raw_column_name IS NULL THEN
             RAISE DEBUG '[Job %] analyse_external_idents: Skipping column as its name is null.', p_job_id;
             CONTINUE;
        END IF;

        IF v_add_separator THEN v_unpivot_sql := v_unpivot_sql || ' UNION ALL '; END IF;
        v_unpivot_sql := v_unpivot_sql || format(
             $$SELECT dt.row_id,
                     %1$L AS source_column_name_in_data_table,
                     %2$L AS ident_type_code_to_join_on,
                     NULLIF(dt.%3$I, '') AS ident_value,
                     FALSE AS is_hierarchical
             FROM public.%4$I dt
             JOIN temp_relevant_rows tr ON tr.data_row_id = dt.row_id
             WHERE NULLIF(dt.%5$I, '') IS NOT NULL$$,
             v_col_rec.raw_column_name, -- %1$L Name of column in _data table
             v_col_rec.ident_code,      -- %2$L Code to join with external_ident_type
             v_col_rec.raw_column_name, -- %3$I Column to select value from
             v_data_table_name,         -- %4$I
             v_col_rec.raw_column_name  -- %5$I
        );
        v_add_separator := TRUE;
    END LOOP;

    -- ============================================================================
    -- Step 1b: Process HIERARCHICAL identifiers (multiple component columns per type)
    -- ============================================================================

    -- Create temp table to track hierarchical validation errors per row
    CREATE TEMP TABLE temp_hierarchical_validation (
        data_row_id INTEGER,
        type_code TEXT,
        error_jsonb JSONB,
        combined_path TEXT,  -- The concatenated ltree path if valid
        PRIMARY KEY (data_row_id, type_code)
    ) ON COMMIT DROP;

    -- Process each hierarchical identifier type
    FOR v_hier_type IN
        SELECT eit.id, eit.code, eit.labels
        FROM public.external_ident_type_enabled eit
        WHERE eit.shape = 'hierarchical'
          AND eit.labels IS NOT NULL
        ORDER BY eit.priority
    LOOP
        v_labels_array := string_to_array(ltree2text(v_hier_type.labels), '.');
        v_path_col_name := v_hier_type.code || '_path';

        RAISE DEBUG '[Job %] analyse_external_idents: Processing hierarchical type "%" with labels: %',
            p_job_id, v_hier_type.code, v_labels_array;

        -- Build the validation and concatenation SQL for this hierarchical type
        -- We need to:
        -- 1. Check if ANY components are provided (to determine if we should validate)
        -- 2. Check ALL-OR-NOTHING: if some provided, all must be provided
        -- 3. Validate ltree characters for each component
        -- 4. Concatenate into path

        v_hier_select_cols := '';
        v_hier_concat_expr := '';
        v_hier_validation_expr := '';
        v_hier_allornone_check := '';
        v_label_index := 0;

        FOREACH v_label IN ARRAY v_labels_array
        LOOP
            -- Build column references
            IF v_label_index > 0 THEN
                v_hier_concat_expr := v_hier_concat_expr || ' || ''.'' || ';
                v_hier_allornone_check := v_hier_allornone_check || ' OR ';
            END IF;

            v_hier_concat_expr := v_hier_concat_expr || format('COALESCE(NULLIF(dt.%I, ''''), '''')',
                v_hier_type.code || '_' || v_label || '_raw');

            v_hier_allornone_check := v_hier_allornone_check || format('NULLIF(dt.%I, '''') IS NOT NULL',
                v_hier_type.code || '_' || v_label || '_raw');

            -- Build validation expression for this component
            IF v_label_index > 0 THEN
                v_hier_validation_expr := v_hier_validation_expr || ' || ';
            END IF;
            v_hier_validation_expr := v_hier_validation_expr || format($val$
                CASE
                    WHEN NULLIF(dt.%1$I, '') IS NOT NULL AND dt.%1$I !~ '^[A-Za-z0-9_]+$'
                    THEN jsonb_build_object(%2$L, 'Invalid characters in %3$s (allowed: A-Z, a-z, 0-9, _)')
                    ELSE '{}'::jsonb
                END
            $val$,
                v_hier_type.code || '_' || v_label || '_raw',  -- %1$I column name
                v_hier_type.code || '_' || v_label || '_raw',  -- %2$L error key
                v_label                                         -- %3$s label name for message
            );

            v_label_index := v_label_index + 1;
        END LOOP;

        -- Insert hierarchical validation results
        -- This handles:
        -- 1. All-or-nothing validation
        -- 2. Character validation for each component
        -- 3. Path concatenation
        v_sql := format($hier_val$
            INSERT INTO temp_hierarchical_validation (data_row_id, type_code, error_jsonb, combined_path)
            SELECT
                dt.row_id,
                %1$L AS type_code,
                -- Error aggregation
                CASE
                    -- All-or-nothing check: if some components present but not all
                    WHEN (%2$s) AND NOT (
                        -- Check ALL components are present
                        %3$s
                    ) THEN jsonb_build_object(%4$L, 'Hierarchical identifier requires all components: ' || %5$L)
                    -- Character validation errors
                    WHEN (%2$s) THEN (%6$s)
                    ELSE '{}'::jsonb
                END AS error_jsonb,
                -- Combined path (only if all components present and valid)
                CASE
                    WHEN (%3$s) THEN %7$s
                    ELSE NULL
                END AS combined_path
            FROM public.%8$I dt
            JOIN temp_relevant_rows tr ON tr.data_row_id = dt.row_id
            WHERE (%2$s)  -- At least one component is provided
        $hier_val$,
            v_hier_type.code,              -- %1$L type code
            v_hier_allornone_check,        -- %2$s any component present check
            replace(v_hier_allornone_check, ' OR ', ' AND '),  -- %3$s all components present check
            v_hier_type.code || '_' || v_labels_array[1] || '_raw',  -- %4$L first column for error key
            array_to_string(v_labels_array, ', '),  -- %5$L labels list for error message
            v_hier_validation_expr,        -- %6$s character validation
            v_hier_concat_expr,            -- %7$s path concatenation
            v_data_table_name              -- %8$I data table name
        );

        RAISE DEBUG '[Job %] analyse_external_idents: Hierarchical validation SQL for type "%": %', p_job_id, v_hier_type.code, v_sql;
        EXECUTE v_sql;

        -- Add to unpivot SQL for hierarchical types (using the combined path)
        IF v_add_separator THEN v_unpivot_sql := v_unpivot_sql || ' UNION ALL '; END IF;
        v_unpivot_sql := v_unpivot_sql || format(
            $$SELECT
                thv.data_row_id AS row_id,
                %1$L AS source_column_name_in_data_table,
                %2$L AS ident_type_code_to_join_on,
                thv.combined_path AS ident_value,
                TRUE AS is_hierarchical
            FROM temp_hierarchical_validation thv
            WHERE thv.type_code = %2$L
              AND thv.combined_path IS NOT NULL
              AND (thv.error_jsonb IS NULL OR thv.error_jsonb = '{}'::jsonb)$$,
            v_path_col_name,    -- %1$L source column name (the path column)
            v_hier_type.code    -- %2$L type code
        );
        v_add_separator := TRUE;

        -- Update the _data table with the computed path for valid hierarchical identifiers
        v_sql := format($path_update$
            UPDATE public.%1$I dt SET
                %2$I = thv.combined_path::ltree
            FROM temp_hierarchical_validation thv
            WHERE dt.row_id = thv.data_row_id
              AND thv.type_code = %3$L
              AND thv.combined_path IS NOT NULL
              AND (thv.error_jsonb IS NULL OR thv.error_jsonb = '{}'::jsonb)
        $path_update$,
            v_data_table_name,  -- %1$I
            v_path_col_name,    -- %2$I
            v_hier_type.code    -- %3$L
        );
        RAISE DEBUG '[Job %] analyse_external_idents: Updating path column for type "%": %', p_job_id, v_hier_type.code, v_sql;
        EXECUTE v_sql;
    END LOOP;

    IF v_unpivot_sql = '' THEN
        RAISE DEBUG '[Job %] analyse_external_idents: No external ident values found in batch. Skipping further analysis.', p_job_id;
        v_sql := format($$
            UPDATE public.%1$I dt SET
                state = %2$L,
                errors = jsonb_build_object('external_idents', 'No identifier provided or mapped correctly for external_idents step'),
                operation = 'insert'::public.import_row_operation_type,
                action = %3$L,
                last_completed_priority = %4$L
            WHERE EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id);
        $$, v_data_table_name, 'error', 'skip'::public.import_row_action_type, v_step.priority);
        RAISE DEBUG '[Job %] analyse_external_idents: Marking rows as error (no identifiers) with SQL: %', p_job_id, v_sql;
        EXECUTE v_sql;
        GET DIAGNOSTICS v_error_count = ROW_COUNT;
        RAISE DEBUG '[Job %] analyse_external_idents (Batch): Finished analysis for batch. Errors: % (all rows missing identifiers)', p_job_id, v_error_count;
        RETURN;
    END IF;

    -- Populate raw unpivoted idents
    v_sql := format('INSERT INTO temp_raw_unpivoted_idents (data_row_id, source_ident_code, ident_type_code, ident_value, is_hierarchical) %s', v_unpivot_sql);
    RAISE DEBUG '[Job %] analyse_external_idents: Populating temp_raw_unpivoted_idents with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 1a': each regular identifier value must pass its type's rule, unless the value
    -- carries an exemption (public.external_ident_exemption). The rule's SQL comes from
    -- admin.external_ident_rule_sql, the one definition of the rule: the expression first, then
    -- the chosen check function, inlined into one set-based statement per type. A failing value
    -- is an error in its own column with the rule's message. The errors join the per-row
    -- validation errors, gathered per type in temp_hierarchical_validation and merged into the
    -- row's errors in Step 2b.
    FOR v_rule_type IN
        SELECT eit.* FROM public.external_ident_type AS eit
         WHERE eit.shape = 'regular'
           AND (eit.value_expression IS NOT NULL OR eit.check_function IS NOT NULL)
           AND EXISTS (SELECT 1 FROM temp_raw_unpivoted_idents AS raw
                        WHERE raw.ident_type_code = eit.code AND NOT raw.is_hierarchical)
    LOOP
        v_sql := format($rule$
            INSERT INTO temp_hierarchical_validation (data_row_id, type_code, error_jsonb)
            SELECT raw.data_row_id, raw.ident_type_code, jsonb_build_object(raw.source_ident_code, failure.message)
              FROM temp_raw_unpivoted_idents AS raw
             CROSS JOIN LATERAL (SELECT %1$s AS message) AS failure
             WHERE raw.ident_type_code = %2$L
               AND NOT raw.is_hierarchical
               AND failure.message IS NOT NULL
               AND NOT EXISTS (
                   SELECT 1 FROM public.external_ident_exemption AS ex
                    WHERE ex.type_id = %3$L AND ex.ident = raw.ident_value
               )$rule$,
            admin.external_ident_rule_sql(v_rule_type, 'raw.ident_value'), -- %1$s
            v_rule_type.code,                                             -- %2$L
            v_rule_type.id);                                              -- %3$L
        RAISE DEBUG '[Job %] analyse_external_idents: Checking values of type % with SQL: %', p_job_id, v_rule_type.code, v_sql;
        EXECUTE v_sql;
    END LOOP;

    -- Now, perform the lookup on only the unique identifiers from the batch.
    -- For regular identifiers: lookup by ident field
    -- For hierarchical identifiers: lookup by idents field (ltree)
    v_sql := format($$
        WITH distinct_idents AS (
            SELECT DISTINCT ident_type_code, ident_value, is_hierarchical
            FROM temp_raw_unpivoted_idents
        ),
        -- Pre-validate hierarchical ident values before attempting ltree cast
        distinct_idents_with_ltree AS (
            SELECT
                di.*,
                -- Only generate ltree value if it's hierarchical AND valid format
                CASE
                    WHEN di.is_hierarchical
                         AND NULLIF(di.ident_value, '') IS NOT NULL
                         AND di.ident_value ~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$'
                    THEN di.ident_value::ltree
                    ELSE NULL
                END AS ident_value_ltree
            FROM distinct_idents di
        ),
        resolved_distinct_idents AS (
            SELECT
                di.ident_type_code,
                di.ident_value,
                di.is_hierarchical,
                xit.id AS ident_type_id,
                -- For regular: lookup by ident. For hierarchical: lookup by idents
                CASE
                    WHEN di.is_hierarchical THEN xi_hier.legal_unit_id
                    ELSE xi_reg.legal_unit_id
                END AS resolved_lu_id,
                CASE
                    WHEN di.is_hierarchical THEN xi_hier.establishment_id
                    ELSE xi_reg.establishment_id
                END AS resolved_est_id,
                CASE
                    WHEN di.is_hierarchical THEN (conflicting_est_hier.legal_unit_id IS NOT NULL)
                    ELSE (conflicting_est_reg.legal_unit_id IS NOT NULL)
                END AS conflicting_est_is_formal
            FROM distinct_idents_with_ltree di
            LEFT JOIN public.external_ident_type_enabled xit ON xit.code = di.ident_type_code
            -- Regular identifier lookup
            LEFT JOIN public.external_ident xi_reg
                ON NOT di.is_hierarchical
                AND xi_reg.type_id = xit.id
                AND xi_reg.ident = di.ident_value
            LEFT JOIN public.establishment conflicting_est_reg
                ON conflicting_est_reg.id = xi_reg.establishment_id
            -- Hierarchical identifier lookup (using pre-validated ltree)
            LEFT JOIN public.external_ident xi_hier
                ON di.is_hierarchical
                AND xi_hier.type_id = xit.id
                AND di.ident_value_ltree IS NOT NULL
                AND xi_hier.idents = di.ident_value_ltree
            LEFT JOIN public.establishment conflicting_est_hier
                ON conflicting_est_hier.id = xi_hier.establishment_id
        )
        INSERT INTO temp_unpivoted_idents (data_row_id, ident_type_code, source_ident_code, ident_value, ident_type_id, resolved_lu_id, resolved_est_id, is_cross_type_conflict, conflicting_unit_jsonb, conflicting_est_is_formal, is_hierarchical)
        SELECT
            up.data_row_id,
            up.ident_type_code,
            up.source_ident_code,
            up.ident_value,
            rdi.ident_type_id,
            rdi.resolved_lu_id,
            rdi.resolved_est_id,
            CASE %1$L -- v_job_mode
                WHEN 'legal_unit' THEN (rdi.resolved_est_id IS NOT NULL)
                WHEN 'establishment_formal' THEN (rdi.resolved_lu_id IS NOT NULL OR (rdi.resolved_est_id IS NOT NULL AND NOT rdi.conflicting_est_is_formal))
                WHEN 'establishment_informal' THEN (rdi.resolved_lu_id IS NOT NULL OR (rdi.resolved_est_id IS NOT NULL AND rdi.conflicting_est_is_formal))
                ELSE FALSE
            END AS is_cross_type_conflict,
            CASE %1$L -- v_job_mode
                WHEN 'legal_unit' THEN
                    CASE WHEN rdi.resolved_est_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value) ELSE NULL END
                WHEN 'establishment_formal' THEN
                    CASE
                        WHEN rdi.resolved_lu_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        WHEN rdi.resolved_est_id IS NOT NULL AND NOT rdi.conflicting_est_is_formal THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        ELSE NULL
                    END
                WHEN 'establishment_informal' THEN
                    CASE
                        WHEN rdi.resolved_lu_id IS NOT NULL THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        WHEN rdi.resolved_est_id IS NOT NULL AND rdi.conflicting_est_is_formal THEN jsonb_build_object(up.source_ident_code, up.ident_value)
                        ELSE NULL
                    END
                ELSE NULL
            END AS conflicting_unit_jsonb,
            COALESCE(rdi.conflicting_est_is_formal, FALSE),
            up.is_hierarchical
        FROM temp_raw_unpivoted_idents up
        LEFT JOIN resolved_distinct_idents rdi
            ON up.ident_type_code = rdi.ident_type_code
            AND up.ident_value = rdi.ident_value
            AND up.is_hierarchical = rdi.is_hierarchical;
    $$, v_job_mode);
    RAISE DEBUG '[Job %] analyse_external_idents: Populating temp_unpivoted_idents with resolved data: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- FUNDAMENTAL ALGORITHM IMPROVEMENT: Index the temp table for optimal performance
    PERFORM admin.index_temp_unpivoted_idents('temp_unpivoted_idents');

    DROP TABLE temp_raw_unpivoted_idents;

    -- Step 1c: Compute Entity Signatures (EARLY)
    -- We need entity signatures early to distinguish between "duplicate rows" (error)
    -- and "multiple rows for same entity" (temporal data/valid).
    CREATE TEMP TABLE temp_entity_signatures (
        data_row_id INTEGER PRIMARY KEY,
        entity_signature JSONB
    ) ON COMMIT DROP;

    v_sql := $$
        INSERT INTO temp_entity_signatures (data_row_id, entity_signature)
        SELECT
            tr.data_row_id,
            COALESCE(
                jsonb_object_agg(tui.ident_type_code, tui.ident_value)
                FILTER (WHERE tui.ident_value IS NOT NULL),
                '{}'::jsonb
            ) as entity_signature
        FROM temp_relevant_rows tr
        LEFT JOIN temp_unpivoted_idents tui ON tui.data_row_id = tr.data_row_id
        WHERE tui.ident_type_id IS NOT NULL
        GROUP BY tr.data_row_id;
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Computing entity signatures with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 1d: Detect duplicate identifiers across multiple rows
    IF to_regclass('pg_temp.temp_duplicate_idents') IS NOT NULL THEN
        DROP TABLE temp_duplicate_idents;
    END IF;
    CREATE TEMP TABLE temp_duplicate_idents (
        data_row_id INTEGER,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        affected_row_ids INTEGER[],
        row_count INTEGER,
        PRIMARY KEY (data_row_id, source_ident_code)
    ) ON COMMIT DROP;

    -- Check for duplicate identifiers across multiple rows.
    -- When unique_units=TRUE: any duplicate ident across rows is an error (simple check).
    -- When unique_units=FALSE: only flag duplicates that resolve to *different* entities
    --   (multiple rows for the same entity are valid temporal data).
    IF v_unique_units THEN
        -- Simple: any ident appearing on more than one row is a duplicate error
        v_sql := $$
            WITH DuplicateGroups AS (
                SELECT
                    tui.ident_type_code,
                    tui.ident_value,
                    array_agg(DISTINCT tui.data_row_id ORDER BY tui.data_row_id) AS affected_row_ids,
                    COUNT(DISTINCT tui.data_row_id) AS row_count
                FROM temp_unpivoted_idents tui
                JOIN public.external_ident_type_enabled xit ON xit.id = tui.ident_type_id
                WHERE tui.ident_type_id IS NOT NULL
                  AND tui.ident_value IS NOT NULL
                  AND tui.is_cross_type_conflict IS FALSE
                GROUP BY tui.ident_type_code, tui.ident_value
                HAVING COUNT(DISTINCT tui.data_row_id) > 1
            )
        $$;
    ELSE
        -- History mode: only flag duplicates that resolve to conflicting entities
        v_sql := $$
            WITH DuplicateGroups AS (
                SELECT
                    tui.ident_type_code,
                    tui.ident_value,
                    array_agg(DISTINCT tui.data_row_id ORDER BY tui.data_row_id) AS affected_row_ids,
                    COUNT(DISTINCT tui.data_row_id) AS row_count,
                    COUNT(DISTINCT COALESCE(tui.resolved_lu_id, 0)) AS distinct_lu_count,
                    COUNT(DISTINCT COALESCE(tui.resolved_est_id, 0)) AS distinct_est_count,
                    COUNT(DISTINCT tes.entity_signature) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) AS distinct_new_entity_signatures
                FROM temp_unpivoted_idents tui
                JOIN public.external_ident_type_enabled xit ON xit.id = tui.ident_type_id
                LEFT JOIN temp_entity_signatures tes ON tes.data_row_id = tui.data_row_id
                WHERE tui.ident_type_id IS NOT NULL
                  AND tui.ident_value IS NOT NULL
                  AND tui.is_cross_type_conflict IS FALSE
                GROUP BY tui.ident_type_code, tui.ident_value
                HAVING COUNT(DISTINCT tui.data_row_id) > 1
                   AND (
                       COUNT(DISTINCT tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL) > 1
                       OR
                       COUNT(DISTINCT tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL) > 1
                       OR
                       (COUNT(*) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) > 0
                        AND COUNT(*) FILTER (WHERE tui.resolved_lu_id IS NOT NULL OR tui.resolved_est_id IS NOT NULL) > 0)
                       OR
                       (COUNT(DISTINCT tes.entity_signature) FILTER (WHERE tui.resolved_lu_id IS NULL AND tui.resolved_est_id IS NULL) > 1)
                   )
            )
        $$;
    END IF;

    v_sql := v_sql || $$
        INSERT INTO temp_duplicate_idents (data_row_id, source_ident_code, ident_type_code, ident_value, affected_row_ids, row_count)
        SELECT
            tui.data_row_id,
            tui.source_ident_code,
            dg.ident_type_code,
            dg.ident_value,
            dg.affected_row_ids,
            dg.row_count
        FROM DuplicateGroups dg
        JOIN temp_unpivoted_idents tui
            ON tui.ident_type_code = dg.ident_type_code
            AND tui.ident_value = dg.ident_value
            AND tui.data_row_id = ANY(dg.affected_row_ids);
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Detecting duplicate identifiers with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Debug: Log detected duplicates
    DECLARE
        dup_rec RECORD;
        dup_count INT;
    BEGIN
        v_sql := 'SELECT COUNT(DISTINCT (ident_type_code, ident_value)) FROM temp_duplicate_idents';
        EXECUTE v_sql INTO dup_count;
        RAISE DEBUG '[Job %] analyse_external_idents: Found % duplicate identifier group(s)', p_job_id, COALESCE(dup_count, 0);

        IF dup_count > 0 THEN
            FOR dup_rec IN
                SELECT DISTINCT ON (ident_type_code, ident_value)
                    ident_type_code, ident_value, affected_row_ids, row_count
                FROM temp_duplicate_idents
                ORDER BY ident_type_code, ident_value
                LIMIT 10
            LOOP
                RAISE DEBUG '[Job %]   DUPLICATE: type=%, value=%, rows=%, count=%',
                    p_job_id, dup_rec.ident_type_code, dup_rec.ident_value,
                    dup_rec.affected_row_ids, dup_rec.row_count;
            END LOOP;
        END IF;
    END;

    -- Debug: Log contents of temp_unpivoted_idents (sample from relevant rows)
    DECLARE
        tui_rec RECORD;
    BEGIN
        RAISE DEBUG '[Job %] analyse_external_idents: Contents of temp_unpivoted_idents (sample):', p_job_id;
        FOR tui_rec IN
            SELECT tui.*
            FROM temp_unpivoted_idents AS tui
            JOIN temp_relevant_rows AS tr ON tr.data_row_id = tui.data_row_id
            ORDER BY tui.data_row_id, tui.source_ident_code
            LIMIT 50
        LOOP
            RAISE DEBUG '[Job %]   TUI: data_row_id=%, source_ident_code=%, ident_value=%, ident_type_id=%, resolved_lu_id=%, resolved_est_id=%, is_hierarchical=%',
                        p_job_id, tui_rec.data_row_id, tui_rec.source_ident_code, tui_rec.ident_value, tui_rec.ident_type_id, tui_rec.resolved_lu_id, tui_rec.resolved_est_id, tui_rec.is_hierarchical;
        END LOOP;
    END;

    -- Step 2: Identify and Aggregate Errors, Determine Operation and Action
    -- PERFORMANCE: Use explicit temp tables instead of nested CTEs to prevent
    -- PostgreSQL query planner from re-evaluating complex expressions.
    -- Each temp table is created with silent removal pattern for transaction inspection.

    -- Step 2a: Create temp_aggregated_idents - aggregates identifier data per row
    IF to_regclass('pg_temp.temp_aggregated_idents') IS NOT NULL THEN DROP TABLE temp_aggregated_idents; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_aggregated_idents ON COMMIT DROP AS
        SELECT
            tui.data_row_id,
            COUNT(tui.ident_value) FILTER (WHERE tui.ident_value IS NOT NULL) AS num_raw_idents_with_value,
            COUNT(tui.ident_type_id) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS num_valid_type_idents_with_value,
            array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NULL) as unknown_ident_codes,
            array_to_string(array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL AND tui.ident_type_id IS NULL), ', ') as unknown_ident_codes_text,
            array_agg(DISTINCT tui.source_ident_code) FILTER (WHERE tui.ident_value IS NOT NULL) as all_input_ident_codes_with_value,
            COUNT(DISTINCT tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS distinct_lu_ids,
            COUNT(DISTINCT tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS distinct_est_ids,
            MAX(tui.resolved_lu_id) FILTER (WHERE tui.resolved_lu_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS final_lu_id,
            MAX(tui.resolved_est_id) FILTER (WHERE tui.resolved_est_id IS NOT NULL AND tui.ident_type_id IS NOT NULL) AS final_est_id,
            jsonb_object_agg(tui.ident_type_code, tui.ident_value) FILTER (WHERE tui.ident_type_id IS NOT NULL AND tui.ident_value IS NOT NULL) AS entity_signature,
            -- Pre-compute hash for fast COUNT(DISTINCT) comparisons
            md5(COALESCE(jsonb_object_agg(tui.ident_type_code, tui.ident_value ORDER BY tui.ident_type_code) FILTER (WHERE tui.ident_type_id IS NOT NULL AND tui.ident_value IS NOT NULL), '{}')::text) AS entity_signature_hash,
            -- Aggregate cross-type conflicts: key is source_ident_code, value is conflict message
            jsonb_object_agg(
                tui.source_ident_code,
                'Identifier already used by a ' ||
                CASE
                    WHEN %2$L = 'legal_unit' AND tui.resolved_est_id IS NOT NULL THEN 'Establishment'
                    WHEN %2$L = 'establishment_formal' THEN
                        CASE
                            WHEN tui.resolved_lu_id IS NOT NULL THEN 'Legal Unit'
                            WHEN tui.resolved_est_id IS NOT NULL AND NOT tui.conflicting_est_is_formal THEN 'Informal Establishment'
                            ELSE 'other conflicting unit for formal est'
                        END
                    WHEN %2$L = 'establishment_informal' THEN
                        CASE
                            WHEN tui.resolved_lu_id IS NOT NULL THEN 'Legal Unit'
                            WHEN tui.resolved_est_id IS NOT NULL AND tui.conflicting_est_is_formal THEN 'Formal Establishment'
                            ELSE 'other conflicting unit for informal est'
                        END
                    ELSE 'different unit type'
                END || ': ' || tui.conflicting_unit_jsonb::TEXT
            ) FILTER (WHERE tui.is_cross_type_conflict IS TRUE) AS cross_type_conflict_errors
        FROM temp_unpivoted_idents tui
        GROUP BY tui.data_row_id
    $$, v_data_table_name, v_job_mode);
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_aggregated_idents: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 2b: Create temp_ordered_batch_entities - joins with data table and computes window functions
    IF to_regclass('pg_temp.temp_ordered_batch_entities') IS NOT NULL THEN DROP TABLE temp_ordered_batch_entities; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_ordered_batch_entities ON COMMIT DROP AS
        WITH HierarchicalErrors AS (
            -- Aggregate hierarchical validation errors per row
            SELECT
                data_row_id,
                COALESCE(
                    jsonb_object_agg(k, v) FILTER (WHERE error_jsonb IS NOT NULL AND error_jsonb != '{}'::jsonb),
                    '{}'::jsonb
                ) AS hier_errors
            FROM temp_hierarchical_validation
            CROSS JOIN LATERAL jsonb_each_text(COALESCE(error_jsonb, '{}'::jsonb)) AS e(k, v)
            GROUP BY data_row_id
        ),
        RowChecks AS (
            SELECT
                orig.data_row_id,
                dt.valid_from,
                COALESCE(ai.num_raw_idents_with_value, 0) AS num_raw_idents_with_value,
                COALESCE(ai.num_valid_type_idents_with_value, 0) AS num_valid_type_idents_with_value,
                ai.unknown_ident_codes,
                ai.unknown_ident_codes_text,
                ai.all_input_ident_codes_with_value,
                COALESCE(ai.distinct_lu_ids, 0) AS distinct_lu_ids,
                COALESCE(ai.distinct_est_ids, 0) AS distinct_est_ids,
                ai.final_lu_id,
                ai.final_est_id,
                COALESCE(ai.entity_signature, '{}'::jsonb) AS entity_signature,
                ai.entity_signature_hash,
                ai.cross_type_conflict_errors,
                COALESCE(he.hier_errors, '{}'::jsonb) AS hier_errors,
                (SELECT array_agg(value->>'column_name') FROM jsonb_array_elements(%2$L) value WHERE value->>'purpose' = 'source_input') as all_source_input_ident_codes_for_step
            FROM temp_relevant_rows orig
            JOIN public.%1$I dt ON orig.data_row_id = dt.row_id
            LEFT JOIN temp_aggregated_idents ai ON orig.data_row_id = ai.data_row_id
            LEFT JOIN HierarchicalErrors he ON orig.data_row_id = he.data_row_id
        )
        SELECT
            rc.*,
            ROW_NUMBER() OVER (PARTITION BY rc.entity_signature ORDER BY rc.valid_from NULLS LAST, rc.data_row_id) as rn_in_batch_for_entity,
            FIRST_VALUE(rc.data_row_id) OVER (PARTITION BY rc.entity_signature ORDER BY rc.valid_from NULLS LAST, rc.data_row_id) as actual_founding_row_id
        FROM RowChecks rc
    $$, v_data_table_name, v_ident_data_cols);
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_ordered_batch_entities: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Create indexes for efficient joins
    CREATE INDEX ON temp_ordered_batch_entities (data_row_id);
    CREATE INDEX ON temp_ordered_batch_entities (entity_signature_hash);
    CREATE INDEX ON temp_ordered_batch_entities (final_lu_id, final_est_id);

    -- Step 2c: Create temp_new_entity_duplicates - detects duplicate identifiers across different NEW entities
    IF to_regclass('pg_temp.temp_new_entity_duplicates') IS NOT NULL THEN DROP TABLE temp_new_entity_duplicates; END IF;
    CREATE TEMP TABLE temp_new_entity_duplicates (
        data_row_id INTEGER,
        source_ident_code TEXT,
        ident_type_code TEXT,
        ident_value TEXT,
        affected_row_ids INTEGER[],
        row_count INTEGER,
        PRIMARY KEY (data_row_id, source_ident_code)
    ) ON COMMIT DROP;

    v_sql := $$
        WITH NewEntityDuplicateGroups AS (
            SELECT
                tui.ident_type_code,
                tui.ident_value,
                array_agg(DISTINCT obe.data_row_id ORDER BY obe.data_row_id) AS affected_row_ids,
                COUNT(DISTINCT obe.entity_signature_hash) AS distinct_entity_count
            FROM temp_unpivoted_idents tui
            JOIN temp_ordered_batch_entities obe ON obe.data_row_id = tui.data_row_id
            WHERE tui.ident_type_id IS NOT NULL
              AND tui.ident_value IS NOT NULL
              AND tui.resolved_lu_id IS NULL
              AND tui.resolved_est_id IS NULL
              AND obe.final_lu_id IS NULL
              AND obe.final_est_id IS NULL
            GROUP BY tui.ident_type_code, tui.ident_value
            HAVING COUNT(DISTINCT obe.entity_signature_hash) > 1
        )
        INSERT INTO temp_new_entity_duplicates (data_row_id, source_ident_code, ident_type_code, ident_value, affected_row_ids, row_count)
        SELECT
            tui.data_row_id,
            tui.source_ident_code,
            nedg.ident_type_code,
            nedg.ident_value,
            nedg.affected_row_ids,
            array_length(nedg.affected_row_ids, 1) AS row_count
        FROM NewEntityDuplicateGroups nedg
        JOIN temp_unpivoted_idents tui
            ON tui.ident_type_code = nedg.ident_type_code
            AND tui.ident_value = nedg.ident_value
            AND tui.data_row_id = ANY(nedg.affected_row_ids)
    $$;
    RAISE DEBUG '[Job %] analyse_external_idents: Creating temp_new_entity_duplicates: %', p_job_id, v_sql;
    EXECUTE v_sql;

    -- Step 2d: Create temp_batch_analysis - final analysis results
    IF to_regclass('pg_temp.temp_batch_analysis') IS NOT NULL THEN DROP TABLE temp_batch_analysis; END IF;
    CREATE TEMP TABLE temp_batch_analysis (
        data_row_id INTEGER PRIMARY KEY,
        error_jsonb JSONB,
        resolved_lu_id INT,
        resolved_est_id INT,
        operation public.import_row_operation_type,
        action public.import_row_action_type,
        derived_founding_row_id INTEGER
    ) ON COMMIT DROP;

    -- Step 2e: Create temp_propagated_errors with simplified CTE chain (heavy lifting done in temp tables above)
    IF to_regclass('pg_temp.temp_propagated_errors') IS NOT NULL THEN DROP TABLE temp_propagated_errors; END IF;
    v_sql := format($$
        CREATE TEMP TABLE temp_propagated_errors ON COMMIT DROP AS
        -- PERFORMANCE: Most CTEs have been moved to temp tables (Steps 2a-2c) to prevent
        -- PostgreSQL query planner from re-evaluating complex expressions.
        -- Only ExistingIdents remains as a CTE since it references temp_ordered_batch_entities.
        WITH ExistingIdents AS (
            SELECT
                de.final_lu_id,
                de.final_est_id,
                jsonb_object_agg(xit.code, COALESCE(ei.ident, ei.idents::text)) as idents
            FROM (
                SELECT DISTINCT final_lu_id, final_est_id
                FROM temp_ordered_batch_entities
                WHERE final_lu_id IS NOT NULL OR final_est_id IS NOT NULL
            ) de
            JOIN public.external_ident ei ON (ei.legal_unit_id = de.final_lu_id OR ei.establishment_id = de.final_est_id)
            JOIN public.external_ident_type_enabled xit ON ei.type_id = xit.id
            GROUP BY de.final_lu_id, de.final_est_id
        ),
        AnalysisWithOperation AS (
            SELECT
                obe.data_row_id,
                COALESCE(obe.final_lu_id + 1000000000, obe.final_est_id + 2000000000, obe.actual_founding_row_id) as actual_founding_row_id,
                obe.final_lu_id,
                obe.final_est_id,
                obe.entity_signature,
                obe.rn_in_batch_for_entity,
                (
                     SELECT jsonb_object_agg(
                        input_data.ident_code || '_raw',
                        'Input ' || obe.entity_signature::text ||
                        ' matches existing unit ' || existing.idents::text ||
                        ' but attempts to change ' || input_data.ident_code ||
                        ' from ''' || (existing.idents->>input_data.ident_code) ||
                        ''' to ''' || input_data.input_value || ''''
                    )
                    FROM (SELECT key AS ident_code, value#>>'{}' AS input_value FROM jsonb_each(obe.entity_signature)) AS input_data
                    WHERE existing.idents ? input_data.ident_code
                      AND (existing.idents->>input_data.ident_code) IS DISTINCT FROM input_data.input_value
                ) AS unstable_identifier_errors_jsonb,
                (
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'No identifier specified')
                         FROM unnest(obe.all_source_input_ident_codes_for_step) code
                         WHERE obe.num_raw_idents_with_value = 0),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Unknown identifier type(s): ' || obe.unknown_ident_codes_text)
                         FROM unnest(obe.unknown_ident_codes) code
                         WHERE obe.num_raw_idents_with_value > 0 AND obe.num_valid_type_idents_with_value = 0),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Provided identifiers resolve to different Legal Units')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.distinct_lu_ids > 1),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Provided identifiers resolve to different Establishments')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.distinct_est_ids > 1),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(code, 'Identifier(s) ambiguously resolve to both a Legal Unit and an Establishment')
                         FROM unnest(obe.all_input_ident_codes_with_value) code
                         WHERE obe.final_lu_id IS NOT NULL AND obe.final_est_id IS NOT NULL AND obe.final_lu_id != obe.final_est_id),
                        '{}'::jsonb
                    ) ||
                    COALESCE(obe.cross_type_conflict_errors, '{}'::jsonb) ||
                    COALESCE(obe.hier_errors, '{}'::jsonb) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(
                            tdi.source_ident_code,
                            'Duplicate identifier: ' || tdi.ident_type_code || '=' || tdi.ident_value ||
                            ' appears in ' || tdi.row_count || ' rows: ' || array_to_string(tdi.affected_row_ids, ', ')
                         )
                         FROM temp_duplicate_idents tdi
                         WHERE tdi.data_row_id = obe.data_row_id),
                        '{}'::jsonb
                    ) ||
                    COALESCE(
                        (SELECT jsonb_object_agg(
                            ned.source_ident_code,
                            'Duplicate identifier: ' || ned.ident_type_code || '=' || ned.ident_value ||
                            ' appears in ' || ned.row_count || ' rows: ' || array_to_string(ned.affected_row_ids, ', ')
                         )
                         FROM temp_new_entity_duplicates ned
                         WHERE ned.data_row_id = obe.data_row_id),
                        '{}'::jsonb
                    )
                ) as base_error_jsonb
            FROM temp_ordered_batch_entities obe
            LEFT JOIN (SELECT DISTINCT id FROM public.legal_unit) lu ON lu.id = obe.final_lu_id
            LEFT JOIN (SELECT DISTINCT id FROM public.establishment) est ON est.id = obe.final_est_id
            -- PERFORMANCE FIX: Changed from IS NOT DISTINCT FROM to COALESCE for hash join optimization.
            -- The original IS NOT DISTINCT FROM forced nested loop joins, creating 620B row cartesian product.
            -- Using COALESCE(-1) as sentinel allows hash joins while correctly handling NULL equality.
            -- Result: ~0.7 seconds vs 37+ minutes.
            LEFT JOIN ExistingIdents existing ON COALESCE(existing.final_lu_id, -1) = COALESCE(obe.final_lu_id, -1)
                                             AND COALESCE(existing.final_est_id, -1) = COALESCE(obe.final_est_id, -1)
        ),
        -- This CTE determines the operation based on whether the entity exists in the DB and its order within the batch.
        -- Also pre-computes final_error_jsonb and row_has_error to avoid re-evaluating JSONB expressions
        -- in the window functions of PropagatedErrors CTE.
        OperationDetermination AS (
            SELECT
                awo.*,
                CASE
                    WHEN awo.final_lu_id IS NULL AND awo.final_est_id IS NULL THEN
                        CASE
                            WHEN awo.rn_in_batch_for_entity = 1 THEN 'insert'::public.import_row_operation_type
                            ELSE 'update'::public.import_row_operation_type
                        END
                    ELSE 'update'::public.import_row_operation_type
                END as operation,
                -- Pre-compute final_error_jsonb: simple concatenation since keys are mutually exclusive
                (COALESCE(awo.base_error_jsonb, '{}'::jsonb) || COALESCE(awo.unstable_identifier_errors_jsonb, '{}'::jsonb)) as final_error_jsonb,
                -- Pre-compute row_has_error boolean to avoid re-evaluating JSONB expression in window functions
                ((COALESCE(awo.base_error_jsonb, '{}'::jsonb) || COALESCE(awo.unstable_identifier_errors_jsonb, '{}'::jsonb)) != '{}'::jsonb) as row_has_error
            FROM AnalysisWithOperation awo
        ),
        PropagatedErrors AS (
            SELECT
                od.*,
                -- final_error_jsonb and row_has_error are pre-computed in OperationDetermination
                -- Check if any row within the same new entity has an error (uses pre-computed boolean).
                BOOL_OR(od.row_has_error)
                    OVER (PARTITION BY CASE WHEN od.final_lu_id IS NULL AND od.final_est_id IS NULL THEN od.entity_signature ELSE jsonb_build_object('data_row_id', od.data_row_id) END) as entity_has_error,
                -- Collect row_ids of rows with errors within the same new entity (uses pre-computed boolean).
                array_remove(array_agg(CASE WHEN od.row_has_error THEN od.data_row_id ELSE NULL END)
                    OVER (PARTITION BY CASE WHEN od.final_lu_id IS NULL AND od.final_est_id IS NULL THEN od.entity_signature ELSE jsonb_build_object('data_row_id', od.data_row_id) END), NULL) as entity_error_source_row_ids
            FROM OperationDetermination od
        )
        SELECT
            pe.data_row_id,
            CASE
                WHEN pe.entity_has_error AND pe.final_lu_id IS NULL AND pe.final_est_id IS NULL THEN
                    CASE
                        WHEN pe.final_error_jsonb != '{}'::jsonb THEN pe.final_error_jsonb
                        ELSE jsonb_build_object(
                                 COALESCE((SELECT value->>'column_name' FROM jsonb_array_elements(%4$L) value WHERE value->>'purpose' = 'source_input' LIMIT 1), 'propagated_error'),
                                 'An error on a related new entity row caused this row to be skipped. Source error row(s): ' || array_to_string(pe.entity_error_source_row_ids, ', ')
                             )
                    END
                -- Strategy mismatch: row operation doesn't match the required strategy.
                -- E.g. insert_only but the unit exists (operation=update),
                -- or update_only but the unit doesn't exist (operation=insert).
                WHEN %2$L::public.import_strategy = 'insert_only' AND pe.operation != 'insert'::public.import_row_operation_type THEN
                    pe.final_error_jsonb || jsonb_build_object('strategy_mismatch',
                        'Strategy is ' || %2$L || ' but the resolved operation is ' || pe.operation || '. The unit already exists so it cannot be inserted.')
                WHEN %2$L::public.import_strategy = 'update_only' AND pe.operation != 'update'::public.import_row_operation_type THEN
                    pe.final_error_jsonb || jsonb_build_object('strategy_mismatch',
                        'No unit has these identifiers. This job updates only units that exist (Update only); choose Create and update to add new units.')
                ELSE pe.final_error_jsonb
            END as error_jsonb,
            pe.final_lu_id AS resolved_lu_id,
            pe.final_est_id AS resolved_est_id,
            pe.operation,
            CASE
                WHEN pe.entity_has_error THEN 'skip'::public.import_row_action_type
                WHEN %2$L::public.import_strategy = 'insert_only' AND pe.operation != 'insert'::public.import_row_operation_type THEN 'skip'::public.import_row_action_type
                WHEN %2$L::public.import_strategy = 'update_only' AND pe.operation != 'update'::public.import_row_operation_type THEN 'skip'::public.import_row_action_type
                ELSE 'use'::public.import_row_action_type
            END as action,
            pe.actual_founding_row_id AS derived_founding_row_id
        FROM PropagatedErrors pe;
    $$,
        v_data_table_name,              /* %1$I */
        v_strategy,                     /* %2$L */
        v_job_mode,                     /* %3$L */
        v_ident_data_cols               /* %4$L */
    );
    RAISE DEBUG '[Job %] analyse_external_idents: Materializing PropagatedErrors CTE: %', p_job_id, v_sql;
    EXECUTE v_sql;

    INSERT INTO temp_batch_analysis (data_row_id, error_jsonb, resolved_lu_id, resolved_est_id, operation, action, derived_founding_row_id)
    SELECT * FROM temp_propagated_errors;


    -- Step 3: Single-pass Batch Update for All Rows with dynamically constructed SET clause
    -- FIX: Set state='error' when action='skip' to maintain consistency with CHECK constraint.
    -- Previously, state was only set to 'error' when there were actual errors, but action='skip'
    -- can also occur due to strategy mismatch (e.g., update_only but row is insert).
    v_set_clause := format($$
        state = CASE
            WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != '{}'::jsonb THEN 'error'::public.import_data_state
            WHEN ru.action = 'skip'::public.import_row_action_type THEN 'error'::public.import_data_state
            ELSE 'analysing'::public.import_data_state
        END,
        errors = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != '{}'::jsonb THEN dt.errors || ru.error_jsonb ELSE dt.errors - %1$L::TEXT[] END,
        action = CASE
            WHEN dt.action = 'skip'::public.import_row_action_type THEN 'skip'::public.import_row_action_type
            ELSE ru.action
        END,
        operation = ru.operation,
        founding_row_id = ru.derived_founding_row_id,
        last_completed_priority = %2$L
    $$, v_error_keys_to_clear_arr, v_step.priority);

    IF v_has_lu_id_col THEN
        v_set_clause := v_set_clause || format(', legal_unit_id = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != ''{}''::jsonb THEN NULL ELSE ru.resolved_lu_id END');
    END IF;

    IF v_has_est_id_col THEN
        v_set_clause := v_set_clause || format(', establishment_id = CASE WHEN ru.error_jsonb IS NOT NULL AND ru.error_jsonb != ''{}''::jsonb THEN NULL ELSE ru.resolved_est_id END');
    END IF;

    v_sql := format($$
        UPDATE public.%1$I dt SET
            %2$s -- Dynamic SET clause
        FROM temp_batch_analysis ru
        WHERE dt.row_id = ru.data_row_id
          AND EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = dt.row_id);
    $$, v_data_table_name, v_set_clause);
    RAISE DEBUG '[Job %] analyse_external_idents: Updating all rows in a single pass: %', p_job_id, v_sql;
    EXECUTE v_sql;
    GET DIAGNOSTICS v_update_count = ROW_COUNT;

    -- Recalculate v_error_count for final logging
    v_sql := format($$SELECT COUNT(*) FROM public.%1$I WHERE (errors ?| %2$L::text[]) AND EXISTS (SELECT 1 FROM temp_relevant_rows tr WHERE tr.data_row_id = row_id)$$,
                   v_data_table_name, v_error_keys_to_clear_arr);
    RAISE DEBUG '[Job %] analyse_external_idents: Recalculating error count with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql INTO v_error_count;
    RAISE DEBUG '[Job %] analyse_external_idents: Updated % total rows. Current estimated errors for this step: %', p_job_id, v_update_count, v_error_count;

    -- Unconditionally advance priority for all rows that have not yet passed this step to ensure progress.
    v_sql := format($$
        UPDATE public.%1$I dt SET
            last_completed_priority = %2$L
        WHERE dt.last_completed_priority < %2$L;
    $$, v_data_table_name /* %1$I */, v_step.priority /* %2$L */);
    RAISE DEBUG '[Job %] analyse_external_idents: Unconditionally advancing priority for all applicable rows with SQL: %', p_job_id, v_sql;
    EXECUTE v_sql;
    GET DIAGNOSTICS v_skipped_update_count = ROW_COUNT;
    RAISE DEBUG '[Job %] analyse_external_idents: Advanced last_completed_priority for % total applicable rows.', p_job_id, v_skipped_update_count;

    RAISE DEBUG '[Job %] analyse_external_idents (Batch): Finished analysis for batch. Total errors in batch: %', p_job_id, v_error_count;
EXCEPTION WHEN OTHERS THEN
    RAISE WARNING '[Job %] analyse_external_idents: Error during analysis: %', p_job_id, SQLERRM;
    -- Mark the job itself as failed
    UPDATE public.import_job
    SET error = jsonb_build_object('analyse_external_idents_error', SQLERRM)::TEXT,
        state = 'failed'
    WHERE id = p_job_id;
    RAISE DEBUG '[Job %] analyse_external_idents: Marked job as failed due to error: %', p_job_id, SQLERRM;
    -- Don't re-raise - job is marked as failed
END;
$procedure$
;

CREATE OR REPLACE FUNCTION public.reset(confirmed boolean, scope reset_scope)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
    result JSONB := '{}'::JSONB;
    changed JSONB;
    _activity_count bigint;
    _location_count bigint;
    _contact_count bigint;
    _person_for_unit_count bigint;
    _person_count bigint;
    _tag_for_unit_count bigint;
    _stat_for_unit_count bigint;
    _external_ident_count bigint;
    _legal_relationship_count bigint;
    _power_root_count bigint;
    _establishment_count bigint;
    _legal_unit_count bigint;
    _enterprise_count bigint;
    _power_group_count bigint;
    _image_count bigint;
    _unit_notes_count bigint;
BEGIN
    IF NOT confirmed THEN
        RAISE EXCEPTION 'Action not confirmed.';
    END IF;

    -- Reset stops the worker's work before it deletes, so it works whenever it is pressed:
    -- worker.stop_work_for_reset ends the running task (it rolls back), holds back new tasks until
    -- this transaction ends, and removes the import and recalculation work this reset voids.
    -- result names the work it stopped.
    result := jsonb_build_object('stopped_work', worker.stop_work_for_reset());

    -- Scope: units (and every broader scope): the statistical units and the import jobs that made them
    -- ================================================================

    CASE WHEN scope IN ('units', 'getting-started', 'customisation') THEN
        SELECT COUNT(*) FROM public.activity INTO _activity_count;
        SELECT COUNT(*) FROM public.location INTO _location_count;
        SELECT COUNT(*) FROM public.contact INTO _contact_count;
        SELECT COUNT(*) FROM public.person_for_unit INTO _person_for_unit_count;
        SELECT COUNT(*) FROM public.person INTO _person_count;
        SELECT COUNT(*) FROM public.tag_for_unit INTO _tag_for_unit_count;
        SELECT COUNT(*) FROM public.stat_for_unit INTO _stat_for_unit_count;
        SELECT COUNT(*) FROM public.external_ident INTO _external_ident_count;
        SELECT COUNT(*) FROM public.legal_relationship INTO _legal_relationship_count;
        SELECT COUNT(*) FROM public.power_root INTO _power_root_count;
        SELECT COUNT(*) FROM public.establishment INTO _establishment_count;
        SELECT COUNT(*) FROM public.legal_unit INTO _legal_unit_count;
        SELECT COUNT(*) FROM public.enterprise INTO _enterprise_count;
        SELECT COUNT(*) FROM public.power_group INTO _power_group_count;
        SELECT COUNT(*) FROM public.image INTO _image_count;
        SELECT COUNT(*) FROM public.unit_notes INTO _unit_notes_count;

        -- statistical_unit is emptied together with the relation check tables, which reference it
        -- by NOT ENFORCED foreign keys: TRUNCATE refuses such a key without CASCADE, even with the
        -- tables listed. CASCADE is kept to this statement so that a new enforced key to any table
        -- in the list below still stops reset instead of emptying its table.
        TRUNCATE public.statistical_unit, public.quality_establishment_activity_differs,
                 public.quality_legal_unit_establishment_stat CASCADE;

        TRUNCATE
            public.activity,
            public.location,
            public.contact,
            public.stat_for_unit,
            public.external_ident,
            public.external_ident_exemption,
            public.person_for_unit,
            public.person,
            public.tag_for_unit,
            public.unit_notes,
            public.legal_relationship,
            public.power_root,
            public.quality_establishment_activity_differs,
            public.quality_legal_unit_establishment_stat,
            public.establishment,
            public.legal_unit,
            public.enterprise,
            public.power_group,
            public.image,
            public.timeline_establishment,
            public.timeline_legal_unit,
            public.timeline_enterprise,
            public.timeline_power_group,
            public.timepoints,
            public.timesegments,
            public.timesegments_years,
            public.statistical_unit_staging,
            public.statistical_unit_facet,
            public.statistical_unit_facet_staging,
            public.statistical_unit_facet_dirty_hash_slots,
            public.statistical_history_facet_delta,
            public.statistical_history_facet_delta_staging,
            public.statistical_history_period;

        result := result
            || jsonb_build_object('activity', jsonb_build_object('deleted_count', _activity_count))
            || jsonb_build_object('location', jsonb_build_object('deleted_count', _location_count))
            || jsonb_build_object('contact', jsonb_build_object('deleted_count', _contact_count))
            || jsonb_build_object('person_for_unit', jsonb_build_object('deleted_count', _person_for_unit_count))
            || jsonb_build_object('person', jsonb_build_object('deleted_count', _person_count))
            || jsonb_build_object('tag_for_unit', jsonb_build_object('deleted_count', _tag_for_unit_count))
            || jsonb_build_object('stat_for_unit', jsonb_build_object('deleted_count', _stat_for_unit_count))
            || jsonb_build_object('external_ident', jsonb_build_object('deleted_count', _external_ident_count))
            || jsonb_build_object('legal_relationship', jsonb_build_object('deleted_count', _legal_relationship_count))
            || jsonb_build_object('power_root', jsonb_build_object('deleted_count', _power_root_count))
            || jsonb_build_object('establishment', jsonb_build_object('deleted_count', _establishment_count))
            || jsonb_build_object('legal_unit', jsonb_build_object('deleted_count', _legal_unit_count))
            || jsonb_build_object('enterprise', jsonb_build_object('deleted_count', _enterprise_count))
            || jsonb_build_object('power_group', jsonb_build_object('deleted_count', _power_group_count))
            || jsonb_build_object('image', jsonb_build_object('deleted_count', _image_count))
            || jsonb_build_object('unit_notes', jsonb_build_object('deleted_count', _unit_notes_count));
    ELSE END CASE;

    CASE WHEN scope IN ('units', 'getting-started', 'customisation') THEN
        WITH deleted_import_job AS (
            DELETE FROM public.import_job WHERE id > 0 RETURNING *
        )
        SELECT jsonb_build_object(
            'import_job', jsonb_build_object(
                'deleted_count', (SELECT COUNT(*) FROM deleted_import_job)
            )
        ) INTO changed;
        result := result || changed;
    ELSE END CASE;

    -- ================================================================
    -- Scope: getting-started: the steps of the Getting started menu
    -- ================================================================

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        -- Transient: delete custom definitions before data_source due to RESTRICT FK. See doc/data-model.md
        WITH deleted_import_definition AS (
            DELETE FROM public.import_definition WHERE custom RETURNING *
        )
        SELECT jsonb_build_object(
            'import_definition', jsonb_build_object(
                'deleted_count', (SELECT COUNT(*) FROM deleted_import_definition)
            )
        ) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        WITH deleted_region AS (
            DELETE FROM public.region WHERE id > 0 RETURNING *
        )
        SELECT jsonb_build_object(
            'region', jsonb_build_object(
                'deleted_count', (SELECT COUNT(*) FROM deleted_region)
            )
        ) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        WITH deleted_settings AS (
            DELETE FROM public.settings WHERE only_one_setting = TRUE RETURNING *
        )
        SELECT jsonb_build_object(
            'settings', jsonb_build_object(
                'deleted_count', (SELECT COUNT(*) FROM deleted_settings)
            )
        ) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        WITH deleted_rv AS (
            DELETE FROM public.region_version WHERE custom RETURNING *
        ), changed_rv AS (
            UPDATE public.region_version SET enabled = TRUE
             WHERE NOT custom AND NOT enabled RETURNING *
        )
        SELECT jsonb_build_object('region_version', jsonb_build_object(
            'deleted_count', (SELECT COUNT(*) FROM deleted_rv),
            'changed_count', (SELECT COUNT(*) FROM changed_rv)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        WITH activity_category_to_delete AS (
            SELECT to_delete.id AS id_to_delete
                 , replacement.id AS replacement_id
            FROM public.activity_category AS to_delete
            LEFT JOIN public.activity_category AS replacement
              ON to_delete.path = replacement.path
             AND to_delete.standard_id = replacement.standard_id
             AND NOT replacement.custom
            WHERE to_delete.custom
              AND to_delete.enabled
            ORDER BY to_delete.path
        ), updated_child AS (
            UPDATE public.activity_category AS child
               SET parent_id = to_delete.replacement_id
              FROM activity_category_to_delete AS to_delete
               WHERE to_delete.replacement_id IS NOT NULL
                 AND NOT child.custom
                 AND parent_id = to_delete.id_to_delete
            RETURNING *
        ), deleted_activity_category AS (
            DELETE FROM public.activity_category
             WHERE id in (SELECT id_to_delete FROM activity_category_to_delete)
            RETURNING *
        )
        SELECT jsonb_build_object(
            'deleted_count', (SELECT COUNT(*) FROM deleted_activity_category),
            'changed_children_count', (SELECT COUNT(*) FROM updated_child)
        ) INTO changed;

        WITH changed_activity_category AS (
            UPDATE public.activity_category
            SET enabled = TRUE
            WHERE NOT custom
              AND NOT enabled
            RETURNING *
        )
        SELECT changed || jsonb_build_object(
            'changed_count', (SELECT COUNT(*) FROM changed_activity_category)
        ) INTO changed;
        SELECT jsonb_build_object('activity_category', changed) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        -- The activity category standards as shipped; restoring code_pattern
        -- re-derives the codes (trigger recalculate_activity_category_codes).
        WITH restored AS (
            UPDATE public.activity_category_standard AS t
               SET name = fd.name, description = fd.description, code_pattern = fd.code_pattern,
                   enabled = fd.enabled, lasts_to = fd.lasts_to
              FROM public.activity_category_standard_factory_default AS fd
             WHERE t.code = fd.code
               AND (t.name IS DISTINCT FROM fd.name OR t.description IS DISTINCT FROM fd.description
                    OR t.code_pattern IS DISTINCT FROM fd.code_pattern OR t.enabled IS DISTINCT FROM fd.enabled
                    OR t.lasts_to IS DISTINCT FROM fd.lasts_to)
            RETURNING 1
        )
        SELECT jsonb_build_object('activity_category_standard', jsonb_build_object(
            'changed_count', (SELECT count(*) FROM restored)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        -- sector: custom rows removed; system rows restored as shipped
        -- (public.sector_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.sector WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.sector AS t
               SET name = fd.name, enabled = TRUE
              FROM public.sector_factory_default AS fd
             WHERE NOT t.custom AND t.path = fd.path
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.sector(path, name, enabled, custom)
            SELECT fd.path, fd.name, TRUE, FALSE
              FROM public.sector_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.sector AS t WHERE t.path = fd.path AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('sector', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope IN ('getting-started', 'customisation') THEN
        -- legal_form: custom rows removed; system rows restored as shipped
        -- (public.legal_form_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.legal_form WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.legal_form AS t
               SET name = fd.name, enabled = TRUE
              FROM public.legal_form_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.legal_form(code, name, enabled, custom)
            SELECT fd.code, fd.name, TRUE, FALSE
              FROM public.legal_form_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.legal_form AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('legal_form', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    -- ================================================================
    -- Scope: customisation: the /admin Customisation section restored to
    -- its factory defaults. Users are never touched.
    -- ================================================================

    CASE WHEN scope = 'customisation' THEN
        -- unit_size: custom rows removed; system rows restored as shipped
        -- (public.unit_size_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.unit_size WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.unit_size AS t
               SET name = fd.name, enabled = TRUE
              FROM public.unit_size_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.unit_size(code, name, enabled, custom)
            SELECT fd.code, fd.name, TRUE, FALSE
              FROM public.unit_size_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.unit_size AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('unit_size', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- A shipped import definition may point at a custom data source (vhz18x: a shipped data source
        -- edited before admin.shipped_row_guard became custom, keeping its references). Before custom
        -- data sources go, it points again at the shipped one: the same code, else the one each mode
        -- ships with (migration 20250507000000_import_generate_default_definitions).
        UPDATE public.import_definition AS d
           SET data_source_id = (SELECT s.id FROM public.data_source AS s
                                  WHERE NOT s.custom
                                    AND s.code = COALESCE(
                                        (SELECT s2.code FROM public.data_source AS s2 JOIN public.data_source AS c ON c.code = s2.code
                                          WHERE c.id = d.data_source_id AND NOT s2.custom),
                                        CASE d.mode WHEN 'establishment_informal' THEN 'census'
                                                    WHEN 'generic_unit' THEN 'survey'
                                                    ELSE 'nlr' END))
         WHERE NOT d.custom
           AND d.data_source_id IN (SELECT c.id FROM public.data_source AS c WHERE c.custom);

        -- data_source: custom rows removed; system rows restored as shipped
        -- (public.data_source_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.data_source WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.data_source AS t
               SET name = fd.name, enabled = TRUE
              FROM public.data_source_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.data_source(code, name, enabled, custom)
            SELECT fd.code, fd.name, TRUE, FALSE
              FROM public.data_source_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.data_source AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('data_source', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- foreign_participation: custom rows removed; system rows restored as shipped
        -- (public.foreign_participation_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.foreign_participation WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.foreign_participation AS t
               SET name = fd.name, enabled = TRUE
              FROM public.foreign_participation_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.foreign_participation(code, name, enabled, custom)
            SELECT fd.code, fd.name, TRUE, FALSE
              FROM public.foreign_participation_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.foreign_participation AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('foreign_participation', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- power_group_type: custom rows removed; system rows restored as shipped
        -- (public.power_group_type_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.power_group_type WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.power_group_type AS t
               SET name = fd.name, enabled = TRUE
              FROM public.power_group_type_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name)
            RETURNING 1
        ), added AS (
            INSERT INTO public.power_group_type(code, name, enabled, custom)
            SELECT fd.code, fd.name, TRUE, FALSE
              FROM public.power_group_type_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.power_group_type AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('power_group_type', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- legal_reorg_type: custom rows removed; system rows restored as shipped
        -- (public.legal_reorg_type_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.legal_reorg_type WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.legal_reorg_type AS t
               SET name = fd.name, description = fd.description, enabled = TRUE
              FROM public.legal_reorg_type_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name OR t.description IS DISTINCT FROM fd.description)
            RETURNING 1
        ), added AS (
            INSERT INTO public.legal_reorg_type(code, name, description, enabled, custom)
            SELECT fd.code, fd.name, fd.description, TRUE, FALSE
              FROM public.legal_reorg_type_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.legal_reorg_type AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('legal_reorg_type', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- legal_rel_type: custom rows removed; system rows restored as shipped
        -- (public.legal_rel_type_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.legal_rel_type WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.legal_rel_type AS t
               SET name = fd.name, description = fd.description, primary_influencer_only = fd.primary_influencer_only, enabled = TRUE
              FROM public.legal_rel_type_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name OR t.description IS DISTINCT FROM fd.description OR t.primary_influencer_only IS DISTINCT FROM fd.primary_influencer_only)
            RETURNING 1
        ), added AS (
            INSERT INTO public.legal_rel_type(code, name, description, primary_influencer_only, enabled, custom)
            SELECT fd.code, fd.name, fd.description, fd.primary_influencer_only, TRUE, FALSE
              FROM public.legal_rel_type_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.legal_rel_type AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('legal_rel_type', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- status: custom rows removed, system rows restored as shipped.
        WITH deleted AS (
            DELETE FROM public.status WHERE custom RETURNING 1
        ), restored AS (
            UPDATE public.status AS t
               SET name = fd.name, assigned_by_default = fd.assigned_by_default,
                   used_for_counting = fd.used_for_counting, priority = fd.priority, enabled = TRUE
              FROM public.status_factory_default AS fd
             WHERE NOT t.custom AND t.code = fd.code
               AND (NOT t.enabled OR t.name IS DISTINCT FROM fd.name
                    OR t.assigned_by_default IS DISTINCT FROM fd.assigned_by_default
                    OR t.used_for_counting IS DISTINCT FROM fd.used_for_counting
                    OR t.priority IS DISTINCT FROM fd.priority)
            RETURNING 1
        ), added AS (
            INSERT INTO public.status(code, name, assigned_by_default, used_for_counting, priority, enabled, custom)
            SELECT fd.code, fd.name, fd.assigned_by_default, fd.used_for_counting, fd.priority, TRUE, FALSE
              FROM public.status_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.status AS t WHERE t.code = fd.code AND NOT t.custom)
            RETURNING 1
        )
        SELECT jsonb_build_object('status', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        WITH deleted_tag AS (
            DELETE FROM public.tag WHERE custom RETURNING *
        ), changed_tag AS (
            UPDATE public.tag
               SET enabled = TRUE
             WHERE NOT custom
               AND NOT enabled
             RETURNING *
        )
        SELECT jsonb_build_object(
            'tag', jsonb_build_object(
                'deleted_count', (SELECT COUNT(*) FROM deleted_tag),
                'changed_count', (SELECT COUNT(*) FROM changed_tag)
            )
        ) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- stat_definition: rows not shipped removed; shipped rows restored as shipped
        -- (public.stat_definition_factory_default): edited ones updated, missing ones added.
        WITH deleted AS (
            DELETE FROM public.stat_definition AS t
             WHERE NOT EXISTS (SELECT 1 FROM public.stat_definition_factory_default AS fd WHERE fd.code = t.code)
            RETURNING 1
        ), restored AS (
            UPDATE public.stat_definition AS t
               SET type = fd.type, frequency = fd.frequency, name = fd.name, description = fd.description, priority = fd.priority, enabled = fd.enabled
              FROM public.stat_definition_factory_default AS fd
             WHERE t.code = fd.code AND (t.type IS DISTINCT FROM fd.type OR t.frequency IS DISTINCT FROM fd.frequency OR t.name IS DISTINCT FROM fd.name OR t.description IS DISTINCT FROM fd.description OR t.priority IS DISTINCT FROM fd.priority OR t.enabled IS DISTINCT FROM fd.enabled)
            RETURNING 1
        ), added AS (
            INSERT INTO public.stat_definition(code, type, frequency, name, description, priority, enabled)
            SELECT fd.code, fd.type, fd.frequency, fd.name, fd.description, fd.priority, fd.enabled
              FROM public.stat_definition_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.stat_definition AS t WHERE t.code = fd.code)
            RETURNING 1
        )
        SELECT jsonb_build_object('stat_definition', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    CASE WHEN scope = 'customisation' THEN
        -- external_ident_type: rows not shipped removed; shipped rows restored as shipped
        -- (public.external_ident_type_factory_default): edited ones updated, missing ones added.
        -- A shipped type has no value rule, so restoring it removes the installation's rule.
        WITH deleted AS (
            DELETE FROM public.external_ident_type AS t
             WHERE NOT EXISTS (SELECT 1 FROM public.external_ident_type_factory_default AS fd WHERE fd.code = t.code)
            RETURNING 1
        ), restored AS (
            UPDATE public.external_ident_type AS t
               SET name = fd.name, description = fd.description, priority = fd.priority, enabled = fd.enabled,
                   value_expression = NULL, rule_message = NULL, check_function = NULL
              FROM public.external_ident_type_factory_default AS fd
             WHERE t.code = fd.code AND (t.name IS DISTINCT FROM fd.name OR t.description IS DISTINCT FROM fd.description OR t.priority IS DISTINCT FROM fd.priority OR t.enabled IS DISTINCT FROM fd.enabled OR t.value_expression IS NOT NULL OR t.rule_message IS NOT NULL OR t.check_function IS NOT NULL)
            RETURNING 1
        ), added AS (
            INSERT INTO public.external_ident_type(code, name, description, priority, enabled)
            SELECT fd.code, fd.name, fd.description, fd.priority, fd.enabled
              FROM public.external_ident_type_factory_default AS fd
             WHERE NOT EXISTS (SELECT 1 FROM public.external_ident_type AS t WHERE t.code = fd.code)
            RETURNING 1
        )
        SELECT jsonb_build_object('external_ident_type', jsonb_build_object(
            'deleted_count', (SELECT count(*) FROM deleted),
            'changed_count', (SELECT count(*) FROM restored),
            'added_count', (SELECT count(*) FROM added)
        )) INTO changed;
        result := result || changed;
    ELSE END CASE;

    -- public.activity_category_standard rows are never deleted: they are the
    -- system's standards, restored above to their factory defaults.

    CASE WHEN scope = 'customisation' THEN
        -- quality_check.switched_on: the starting set again, as shipped (public.quality_check_starting_set).
        WITH switched AS (
            UPDATE public.quality_check AS qc
            SET switched_on = (qc.stat_definition_id IS NULL
                               AND qc.rule IN (SELECT s.rule FROM public.quality_check_starting_set() AS s(rule)))
            WHERE qc.switched_on IS DISTINCT FROM (qc.stat_definition_id IS NULL
                               AND qc.rule IN (SELECT s.rule FROM public.quality_check_starting_set() AS s(rule)))
            RETURNING qc.switched_on
        )
        SELECT jsonb_build_object('quality_check', jsonb_build_object(
                   'switched_on_count', count(*) FILTER (WHERE switched_on),
                   'switched_off_count', count(*) FILTER (WHERE NOT switched_on)))
        FROM switched INTO changed;
        result := result || changed;
    ELSE END CASE;

    RETURN result;
END;
$function$
;

END;
