BEGIN;

-- 07z9tt: a refused value gives a short message; the full explanation is separate.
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
            THEN 'no check digit fits the digits before it'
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
            THEN 'the check digit is wrong'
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
            THEN 'the check digit is wrong'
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
            THEN 'the check digits are wrong'
    END
$function$;

CREATE FUNCTION admin.external_ident_rule_explanation(ident_type public.external_ident_type)
RETURNS text
LANGUAGE plpgsql STABLE
AS $external_ident_rule_explanation$
DECLARE
    v_comment text;
    v_parts text[] := ARRAY[]::text[];
BEGIN
    IF ident_type.value_expression IS NOT NULL THEN
        v_parts := v_parts || format('A value must match the regular expression %s.', ident_type.value_expression);
    END IF;
    IF ident_type.check_function IS NOT NULL THEN
        SELECT obj_description(admin.ident_check_function_resolve(ident_type.check_function), 'pg_proc') INTO v_comment;
        v_parts := v_parts || format('It is checked by %s: %s', ident_type.check_function,
                                     COALESCE(v_comment, 'no description.'));
    END IF;
    RETURN NULLIF(array_to_string(v_parts, ' '), '');
END;
$external_ident_rule_explanation$;
COMMENT ON FUNCTION admin.external_ident_rule_explanation(public.external_ident_type) IS
'The full explanation of a type''s rule: its regular expression and its check function with that function''s COMMENT. A refused value''s message (admin.external_ident_rule_sql) is short; this is what the page shows behind its (i), and the HINT of a refused write. NULL when the type has no rule.';

CREATE FUNCTION public.rule_explanation(external_ident_type public.external_ident_type)
RETURNS text
LANGUAGE sql STABLE
AS $rule_explanation$
    SELECT admin.external_ident_rule_explanation(external_ident_type)
$rule_explanation$;
COMMENT ON FUNCTION public.rule_explanation(public.external_ident_type) IS
'Computed field external_ident_type.rule_explanation (PostgREST): admin.external_ident_rule_explanation, for the (i) beside a refused value in import cells and form edits.';
GRANT EXECUTE ON FUNCTION public.rule_explanation(public.external_ident_type) TO authenticated, regular_user, admin_user;

CREATE OR REPLACE FUNCTION admin.external_ident_rule_sql(ident_type external_ident_type, value_sql text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
AS $function$
DECLARE
    v_function regprocedure;
    v_function_sql text := 'NULL';
    v_expression_sql text := '';
BEGIN
    IF ident_type.value_expression IS NULL AND ident_type.check_function IS NULL THEN
        RETURN NULL;
    END IF;
    IF ident_type.value_expression IS NOT NULL THEN
        v_expression_sql := format('WHEN NOT (%1$s ~ %2$L) THEN %3$L',
            value_sql, ident_type.value_expression,
            COALESCE(ident_type.rule_message, 'Not a valid ' || ident_type.name));
    END IF;
    IF ident_type.check_function IS NOT NULL THEN
        v_function := admin.ident_check_function_resolve(ident_type.check_function);
        SELECT format('%I.%I', n.nspname, p.proname)
          INTO v_function_sql
          FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
         WHERE p.oid = v_function;
        -- A NULL reason (valid) makes the whole concatenation NULL. The message is short: the
        -- function's own description is the explanation (admin.external_ident_rule_explanation).
        v_function_sql := format('%1$L || (%2$s(%3$s))::text',
            'Not a valid ' || ident_type.name || ': ', v_function_sql, value_sql);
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
                USING ERRCODE = 'check_violation', DETAIL = format('Value: %s', v_failing_ident),
                      HINT = admin.external_ident_rule_explanation(v_type);
        END IF;
    END LOOP;
    RETURN NULL;
END;
$function$;

DROP FUNCTION public.ident_check_test(text, text, text, text, text[]);
CREATE FUNCTION public.ident_check_test(type_code text, value_expression text, rule_message text, check_function text, samples text[])
 RETURNS TABLE(sample text, error text, detail text)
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
        'SELECT s.sample, f.error, CASE WHEN f.error IS NOT NULL THEN $2 END
           FROM unnest($1) WITH ORDINALITY AS s(sample, n)
          CROSS JOIN LATERAL (SELECT %s AS error) AS f
          ORDER BY s.n', v_rule_sql)
        USING samples, admin.external_ident_rule_explanation(v_type);
END;
$function$;

COMMENT ON FUNCTION public.ident_check_test(text, text, text, text, text[]) IS
'The admin page''s tester: for each sample, the short message the proposed rule gives (NULL: passes), from admin.external_ident_rule_sql like import analysis, and for a failing sample the rule''s full explanation (admin.external_ident_rule_explanation). Changes nothing. The check functions themselves are reached only through this and public.ident_check_function.';
GRANT EXECUTE ON FUNCTION public.ident_check_test(text, text, text, text, text[]) TO authenticated, regular_user, admin_user;

-- 07z9tt: an exemption is removable once no unit stores a value that would then fail.
CREATE FUNCTION public.removal_refusal(exemption public.external_ident_exemption)
RETURNS text
LANGUAGE plpgsql
STABLE
AS $removal_refusal$
DECLARE
    v_type public.external_ident_type;
    v_holder record;
BEGIN
    SELECT t.* INTO v_type FROM public.external_ident_type AS t WHERE t.id = exemption.type_id;
    IF v_type.id IS NULL OR public.external_ident_value_error(v_type, exemption.ident) IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT CASE WHEN ei.legal_unit_id IS NOT NULL THEN 'legal unit'
                WHEN ei.establishment_id IS NOT NULL THEN 'establishment'
                WHEN ei.enterprise_id IS NOT NULL THEN 'enterprise'
                WHEN ei.power_group_id IS NOT NULL THEN 'power group'
                ELSE 'person' END AS unit_kind,
           COALESCE(ei.legal_unit_id, ei.establishment_id, ei.enterprise_id, ei.power_group_id, ei.person_id) AS unit_id,
           COALESCE((SELECT lu.name FROM public.legal_unit AS lu WHERE lu.id = ei.legal_unit_id
                      ORDER BY lu.valid_from DESC LIMIT 1),
                    (SELECT es.name FROM public.establishment AS es WHERE es.id = ei.establishment_id
                      ORDER BY es.valid_from DESC LIMIT 1)) AS unit_name
      INTO v_holder
      FROM public.external_ident AS ei
     WHERE ei.type_id = exemption.type_id AND ei.ident = exemption.ident
     ORDER BY ei.id
     LIMIT 1;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    RETURN format('%s %s is still stored on %s: correct the value there first',
        v_type.name, exemption.ident,
        v_holder.unit_kind || ' ' || v_holder.unit_id || COALESCE(' (' || v_holder.unit_name || ')', ''));
END;
$removal_refusal$;
COMMENT ON FUNCTION public.removal_refusal(public.external_ident_exemption) IS
'Why this exemption cannot be removed now, naming the unit that stores the value, or NULL when it can: removal is refused while a unit stores the value and the value fails its type''s rule, since every stored identifier passes its rule or is exempt. A computed field (removal_refusal) so the dialog shows the refusal when Remove is pressed, before Save; admin.external_ident_exemption_remove_guard raises the same text when the row is deleted.';
GRANT EXECUTE ON FUNCTION public.removal_refusal(public.external_ident_exemption) TO authenticated, regular_user, admin_user;

CREATE FUNCTION admin.external_ident_exemption_remove_guard()
RETURNS trigger
LANGUAGE plpgsql
AS $external_ident_exemption_remove_guard$
DECLARE
    v_refusal text := public.removal_refusal(OLD);
BEGIN
    IF v_refusal IS NOT NULL THEN
        RAISE EXCEPTION '%', v_refusal USING ERRCODE = 'restrict_violation';
    END IF;
    RETURN OLD;
END;
$external_ident_exemption_remove_guard$;
COMMENT ON FUNCTION admin.external_ident_exemption_remove_guard() IS
'Refuses removing an exemption for the reason public.removal_refusal gives (a unit still stores the value and it fails the rule), so every stored identifier passes its rule or is exempt (admin.external_ident_value_guard keeps that on writes). A type being deleted takes its exemptions by ON DELETE CASCADE unrefused, as removal_refusal finds no type. public.reset empties the table by TRUNCATE, which this row trigger does not see.';
CREATE TRIGGER external_ident_exemption_remove_guard
    BEFORE DELETE ON public.external_ident_exemption
    FOR EACH ROW EXECUTE FUNCTION admin.external_ident_exemption_remove_guard();

-- 07z9tt: Save is the one commit point of the identifier type dialog.
CREATE FUNCTION public.external_ident_type_save(
    type_id integer, name text, code text, description text, shape public.external_ident_shape,
    labels text, priority integer, enabled boolean,
    rule_changed boolean, value_expression text, rule_message text, check_function text,
    confirmed_count integer, remove_exemption_ids integer[] DEFAULT '{}')
RETURNS integer
LANGUAGE plpgsql
AS $external_ident_type_save$
DECLARE
    v_code text;
    v_exempted integer := 0;
BEGIN
    SELECT t.code INTO v_code FROM public.external_ident_type AS t WHERE t.id = external_ident_type_save.type_id;
    IF v_code IS NULL THEN
        RAISE EXCEPTION 'No identifier type with id %', external_ident_type_save.type_id;
    END IF;
    IF external_ident_type_save.rule_changed THEN
        v_exempted := public.external_ident_type_rule_apply(
            type_code => v_code,
            value_expression => external_ident_type_save.value_expression,
            rule_message => external_ident_type_save.rule_message,
            check_function => external_ident_type_save.check_function,
            confirmed_count => COALESCE(external_ident_type_save.confirmed_count, 0));
    END IF;
    -- After the rule: a removal is judged against the rule being saved.
    DELETE FROM public.external_ident_exemption AS ex
     WHERE ex.type_id = external_ident_type_save.type_id
       AND ex.id = ANY(COALESCE(external_ident_type_save.remove_exemption_ids, '{}'));
    UPDATE public.external_ident_type AS t
       SET name = external_ident_type_save.name,
           code = external_ident_type_save.code,
           description = external_ident_type_save.description,
           shape = external_ident_type_save.shape,
           labels = NULLIF(external_ident_type_save.labels, '')::public.ltree,
           priority = external_ident_type_save.priority,
           enabled = external_ident_type_save.enabled
     WHERE t.id = external_ident_type_save.type_id;
    RETURN v_exempted;
END;
$external_ident_type_save$;
COMMENT ON FUNCTION public.external_ident_type_save(integer, text, text, text, public.external_ident_shape, text, integer, boolean, boolean, text, text, text, integer, integer[]) IS
'Save of the identifier type dialog, its one commit point: when the rule changed, sets it and exempts the stored values that fail it (public.external_ident_type_rule_apply, confirmed_count being the values the admin saw), then removes the exemptions the admin marked (remove_exemption_ids; admin.external_ident_exemption_remove_guard refuses one a unit still needs, judged by the saved rule), then writes the other fields, all in one transaction: a refusal or failing field write leaves none of rule, exemptions and removals. Returns the number of values exempted.';
GRANT EXECUTE ON FUNCTION public.external_ident_type_save(integer, text, text, text, public.external_ident_shape, text, integer, boolean, boolean, text, text, text, integer, integer[]) TO admin_user;

CREATE FUNCTION public.external_ident_type_rule_preview_listed(
    type_code text, value_expression text, rule_message text DEFAULT NULL, check_function text DEFAULT NULL,
    listed integer DEFAULT 50)
RETURNS TABLE (external_ident_id integer, ident text, unit_type public.statistical_unit_type, unit_id integer, error text,
               failing_count integer)
LANGUAGE sql STABLE
AS $external_ident_type_rule_preview_listed$
    WITH failing AS (
        SELECT p.*, dense_rank() OVER (ORDER BY p.ident) AS value_rank
          FROM public.external_ident_type_rule_preview(type_code, value_expression, rule_message, check_function) AS p
    ), total AS (
        SELECT max(f.value_rank)::integer AS failing_count FROM failing AS f
    )
    SELECT f.external_ident_id, f.ident, f.unit_type, f.unit_id, f.error, total.failing_count
      FROM failing AS f CROSS JOIN total
     WHERE f.value_rank <= listed
     ORDER BY f.ident, f.external_ident_id;
$external_ident_type_rule_preview_listed$;
COMMENT ON FUNCTION public.external_ident_type_rule_preview_listed(text, text, text, text, integer) IS
'What the identifier type dialog shows of public.external_ident_type_rule_preview: the rows of the first `listed` failing values (by value), each carrying failing_count, the number of distinct failing values in all. The admin confirms failing_count, and Save (public.external_ident_type_rule_apply) exempts all of them from the full preview on the server, so a large table is counted in the database and only the listed rows reach the browser. No rows: every stored value passes.';
GRANT EXECUTE ON FUNCTION public.external_ident_type_rule_preview_listed(text, text, text, text, integer) TO admin_user;
COMMENT ON FUNCTION public.external_ident_type_rule_preview(text, text, text, text) IS
'The stored values of the type that would fail the proposed rule and have no exemption, every row: what public.external_ident_type_rule_apply exempts. The dialog shows its count and first values through public.external_ident_type_rule_preview_listed. One set-based statement. Changes nothing. unit_type is NULL for a person''s identifier.';

END;
