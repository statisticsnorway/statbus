BEGIN;

DROP FUNCTION public.user_delete(integer);
DROP FUNCTION public.user_traces(integer);
DROP FUNCTION public.user_deactivate(integer);

CREATE OR REPLACE FUNCTION public.user_delete(p_user_id integer)
 RETURNS TABLE(id integer, email text, deleted_at timestamp with time zone)
 LANGUAGE plpgsql
AS $function$
DECLARE
    _user_delete record;
BEGIN
    UPDATE auth."user" AS u
       SET deleted_at = now()
     WHERE u.id = p_user_id
       AND u.deleted_at IS NULL
    RETURNING u.id, u.email, u.deleted_at INTO _user_delete;

    -- No row means either no such user, or one RLS would not show this caller,
    -- or one already deleted. Idempotent-but-honest: say nothing happened
    -- rather than claim a deletion that did not occur.
    IF _user_delete.id IS NULL THEN
        RETURN;
    END IF;

    -- Revoke the target's refresh sessions so the deletion takes effect on
    -- their NEXT request rather than whenever their current token expires.
    --
    -- NOT public.revoke_session: that function resolves its target from the
    -- CALLER's own JWT sub and can only revoke the caller's own session — it
    -- is the "log myself out" primitive, not an admin one. A direct delete is
    -- what the admin_all_refresh_sessions policy exists for.
    DELETE FROM auth.refresh_session WHERE user_id = p_user_id;

    RETURN QUERY SELECT _user_delete.id, _user_delete.email::text, _user_delete.deleted_at;
END;
$function$
;

COMMENT ON FUNCTION public.user_delete(integer) IS
    'Soft-deletes a user (deleted_at) and revokes their refresh sessions (STATBUS-309). '
    'SECURITY INVOKER on purpose: the admin_all_access RLS policy is the admin gate, and '
    'a DEFINER function would bypass it. Adds no guard logic — the triggers own the rules.';

GRANT EXECUTE ON FUNCTION public.user_delete(integer) TO authenticated;

COMMENT ON FUNCTION public.user_restore(integer) IS
    'Clears deleted_at, restoring a soft-deleted user (STATBUS-309). SECURITY INVOKER, '
    'same reasoning as user_delete.';

DROP TRIGGER prevent_self_removal_trigger ON auth."user";
DROP FUNCTION auth.prevent_self_removal();

CREATE OR REPLACE FUNCTION auth.prevent_self_soft_delete()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    _caller_id integer;
BEGIN
    -- Only a transition INTO the soft-deleted state is a removal. Editing an
    -- already-deleted row, or any update that leaves deleted_at NULL, is not.
    IF OLD.deleted_at IS NOT NULL OR NEW.deleted_at IS NULL THEN
        RETURN NEW;
    END IF;

    _caller_id := auth.uid();

    -- A NULL caller means there is no authenticated identity to compare
    -- against — a superuser/psql session, or migration-time maintenance. Same
    -- treatment the sibling trigger already gives that case: this rule is
    -- about a person removing themselves, and with no person there is nobody
    -- to protect from the mistake.
    IF _caller_id IS NOT NULL AND _caller_id = OLD.id THEN
        RAISE EXCEPTION 'Users cannot delete themselves (%)', OLD.email
            USING HINT = 'Ask another admin to delete this account.';
    END IF;

    RETURN NEW;
END;
$function$
;

COMMENT ON FUNCTION auth.prevent_self_soft_delete() IS
    'Refuses a soft-delete whose caller is the target (STATBUS-309). Universal — '
    'auth.prevent_removal_of_last_admin covers the same ground for admins only, '
    'because that refusal is scoped to the last-admin rule it lives inside.';

CREATE TRIGGER prevent_self_soft_delete_trigger
    BEFORE UPDATE ON auth."user"
    FOR EACH ROW EXECUTE FUNCTION auth.prevent_self_soft_delete();

END;
