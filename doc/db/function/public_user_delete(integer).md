```sql
CREATE OR REPLACE FUNCTION public.user_delete(p_user_id integer)
 RETURNS TABLE(outcome text, trace_table text, trace_rows bigint)
 LANGUAGE plpgsql
AS $function$
DECLARE
    _deleted_id integer;
BEGIN
    IF EXISTS (SELECT 1 FROM public.user_traces(p_user_id)) THEN
        RETURN QUERY SELECT 'has_traces'::text, t.trace_table, t.trace_rows FROM public.user_traces(p_user_id) AS t;
        RETURN;
    END IF;

    -- The guards are the triggers: auth.prevent_self_removal, auth.prevent_removal_of_last_admin; RLS decides
    -- who may delete another user's row. auth.drop_user_role drops the user's login role after the delete.
    DELETE FROM auth."user" AS u WHERE u.id = p_user_id RETURNING u.id INTO _deleted_id;

    -- No row means no such user, or one RLS would not show this caller: say nothing happened.
    IF _deleted_id IS NULL THEN
        RETURN;
    END IF;
    RETURN QUERY SELECT 'deleted'::text, NULL::text, NULL::bigint;
END;
$function$
```
