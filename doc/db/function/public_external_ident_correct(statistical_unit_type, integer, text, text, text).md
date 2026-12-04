```sql
CREATE OR REPLACE FUNCTION public.external_ident_correct(p_unit_type statistical_unit_type, p_unit_id integer, p_code text, p_new_value text, p_note text DEFAULT NULL::text)
 RETURNS text
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_type public.external_ident_type;
    v_current public.external_ident;
    v_old text;
    v_new text := NULLIF(btrim(p_new_value), '');
    v_note text := NULLIF(btrim(p_note), '');
    v_error text;
    v_holder public.external_ident;
    v_line text;
BEGIN
    SELECT * INTO v_type FROM public.external_ident_type AS t WHERE t.code = p_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown identifier type: %', p_code;
    END IF;

    SELECT * INTO v_current FROM public.external_ident AS ei
     WHERE ei.type_id = v_type.id
       AND import.identifier_unit_type(ei) = p_unit_type AND import.identifier_unit_id(ei) = p_unit_id;
    v_old := COALESCE(v_current.ident, v_current.idents::text);
    IF v_old IS NOT DISTINCT FROM v_new THEN
        RETURN NULL;
    END IF;

    IF v_new IS NULL THEN
        IF NOT EXISTS (SELECT 1 FROM public.external_ident AS ei
                        WHERE import.identifier_unit_type(ei) = p_unit_type AND import.identifier_unit_id(ei) = p_unit_id
                          AND ei.id <> v_current.id) THEN
            RAISE EXCEPTION 'Last identifier: % % % would have no identifier left; keep one',
                replace(p_unit_type::text, '_', ' '), quote_literal(import.unit_name(p_unit_type, p_unit_id)),
                public.get_external_idents(p_unit_type, p_unit_id);
        END IF;
        DELETE FROM public.external_ident AS ei WHERE ei.id = v_current.id;
    ELSE
        IF v_type.shape = 'regular' THEN
            v_error := public.external_ident_value_error(v_type, v_new);
            IF v_error IS NOT NULL THEN
                RAISE EXCEPTION '%', v_error;
            END IF;
            SELECT * INTO v_holder FROM public.external_ident AS ei
             WHERE ei.type_id = v_type.id AND ei.shape = 'regular' AND ei.ident = v_new;
            IF FOUND THEN
                RAISE EXCEPTION 'Identifier taken: % % belongs to % % %', p_code, quote_literal(v_new),
                    replace(import.identifier_unit_type(v_holder)::text, '_', ' '),
                    quote_literal(import.unit_name(import.identifier_unit_type(v_holder), import.identifier_unit_id(v_holder))),
                    public.get_external_idents(import.identifier_unit_type(v_holder), import.identifier_unit_id(v_holder));
            END IF;
        END IF;
        IF v_old IS NULL THEN
            INSERT INTO public.external_ident (type_id, shape, ident, idents, legal_unit_id, establishment_id,
                                               enterprise_id, power_group_id, edit_comment)
            VALUES (v_type.id, v_type.shape,
                    CASE WHEN v_type.shape = 'regular' THEN v_new END,
                    CASE WHEN v_type.shape = 'hierarchical' THEN v_new::ltree END,
                    CASE WHEN p_unit_type = 'legal_unit' THEN p_unit_id END,
                    CASE WHEN p_unit_type = 'establishment' THEN p_unit_id END,
                    CASE WHEN p_unit_type = 'enterprise' THEN p_unit_id END,
                    CASE WHEN p_unit_type = 'power_group' THEN p_unit_id END,
                    v_note);
        ELSE
            UPDATE public.external_ident AS ei
               SET ident = CASE WHEN v_type.shape = 'regular' THEN v_new END,
                   idents = CASE WHEN v_type.shape = 'hierarchical' THEN v_new::ltree END,
                   edit_comment = v_note, edit_by_user_id = auth.uid(), edit_at = statement_timestamp()
             WHERE ei.id = v_current.id;
        END IF;
    END IF;

    -- The note says why; without one the line says who, so every change is accounted for.
    v_line := public.identifier_change_text(p_code, v_old, v_new) || COALESCE(
        ': ' || v_note,
        ' (by ' || COALESCE((SELECT u.display_name FROM auth.user AS u WHERE u.id = auth.uid()), current_user::text) || ')');

    MERGE INTO public.unit_notes AS un
    USING (SELECT 1) AS s
    ON COALESCE(un.legal_unit_id, -1) = CASE WHEN p_unit_type = 'legal_unit' THEN p_unit_id ELSE -1 END
       AND COALESCE(un.establishment_id, -1) = CASE WHEN p_unit_type = 'establishment' THEN p_unit_id ELSE -1 END
       AND COALESCE(un.enterprise_id, -1) = CASE WHEN p_unit_type = 'enterprise' THEN p_unit_id ELSE -1 END
       AND COALESCE(un.power_group_id, -1) = CASE WHEN p_unit_type = 'power_group' THEN p_unit_id ELSE -1 END
    WHEN MATCHED THEN
        UPDATE SET notes = un.notes || E'\n\n' || v_line, edit_by_user_id = auth.uid(),
                   edit_at = statement_timestamp(), edit_comment = v_note
    WHEN NOT MATCHED THEN
        INSERT (notes, legal_unit_id, establishment_id, enterprise_id, power_group_id, edit_comment)
        VALUES (v_line,
                CASE WHEN p_unit_type = 'legal_unit' THEN p_unit_id END,
                CASE WHEN p_unit_type = 'establishment' THEN p_unit_id END,
                CASE WHEN p_unit_type = 'enterprise' THEN p_unit_id END,
                CASE WHEN p_unit_type = 'power_group' THEN p_unit_id END,
                v_note);
    RETURN v_line;
END;
$function$
```
