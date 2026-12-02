BEGIN;

-- 5vkk2h: deleting a user removes them when they left no traces; a user who left traces is deactivated.
--
-- Until now public.user_delete only soft-deleted (deleted_at), so accounts made by mistake or for a test stayed
-- forever. It now removes the account for good when nothing in the register refers to the user, and otherwise
-- changes nothing and names what refers to them. The soft delete keeps its body under the name that says what it
-- does: public.user_deactivate (sign-in refused, the account the edits point to kept). public.user_restore undoes it.

-- The self-removal rule covers both removals: a soft delete (UPDATE setting deleted_at) and a delete of the row.
-- It stays a trigger so every writer is covered (the functions below, a direct REST call, psql).
DROP TRIGGER prevent_self_soft_delete_trigger ON auth."user";
DROP FUNCTION auth.prevent_self_soft_delete();

CREATE FUNCTION auth.prevent_self_removal()
RETURNS trigger
LANGUAGE plpgsql
AS $prevent_self_removal$
DECLARE
    _caller_id integer;
BEGIN
    -- Only a transition INTO the deactivated state, or the delete of the row, is a removal. Editing an
    -- already-deactivated row, or any update that leaves deleted_at NULL, is not.
    IF TG_OP = 'UPDATE' AND (OLD.deleted_at IS NOT NULL OR NEW.deleted_at IS NULL) THEN
        RETURN NEW;
    END IF;

    _caller_id := auth.uid();

    -- A NULL caller means there is no authenticated identity to compare against: a superuser/psql session or
    -- migration-time maintenance. This rule is about a person removing themselves; with no person there is
    -- nobody to protect from the mistake.
    IF _caller_id IS NOT NULL AND _caller_id = OLD.id THEN
        RAISE EXCEPTION 'Users cannot delete themselves (%)', OLD.email
            USING HINT = 'Ask another admin to delete this account.';
    END IF;

    RETURN CASE TG_OP WHEN 'DELETE' THEN OLD ELSE NEW END;
END;
$prevent_self_removal$;

COMMENT ON FUNCTION auth.prevent_self_removal() IS
'Refuses a removal whose caller is the target: a deactivation (deleted_at set) or a delete of the row (STATBUS-309, 5vkk2h). Universal: auth.prevent_removal_of_last_admin covers the same ground for admins only, because that refusal is scoped to the last-admin rule it lives inside.';

CREATE TRIGGER prevent_self_removal_trigger
BEFORE UPDATE OR DELETE ON auth."user"
FOR EACH ROW EXECUTE FUNCTION auth.prevent_self_removal();

-- The soft delete, named for what it does.
DROP FUNCTION public.user_delete(integer);

CREATE FUNCTION public.user_deactivate(p_user_id integer)
RETURNS TABLE(id integer, email text, deleted_at timestamp with time zone)
LANGUAGE plpgsql
AS $user_deactivate$
DECLARE
    _user_deactivate record;
BEGIN
    UPDATE auth."user" AS u
       SET deleted_at = now()
     WHERE u.id = p_user_id
       AND u.deleted_at IS NULL
    RETURNING u.id, u.email, u.deleted_at INTO _user_deactivate;

    -- No row means either no such user, or one RLS would not show this caller,
    -- or one already deactivated. Idempotent-but-honest: say nothing happened
    -- rather than claim a deactivation that did not occur.
    IF _user_deactivate.id IS NULL THEN
        RETURN;
    END IF;

    -- Revoke the target's refresh sessions so the deactivation takes effect on
    -- their NEXT request rather than whenever their current token expires.
    --
    -- NOT public.revoke_session: that function resolves its target from the
    -- CALLER's own JWT sub and can only revoke the caller's own session; it
    -- is the "log myself out" primitive, not an admin one. A direct delete is
    -- what the admin_all_refresh_sessions policy exists for.
    DELETE FROM auth.refresh_session WHERE user_id = p_user_id;

    RETURN QUERY SELECT _user_deactivate.id, _user_deactivate.email::text, _user_deactivate.deleted_at;
END;
$user_deactivate$;

COMMENT ON FUNCTION public.user_deactivate(integer) IS
'Deactivates a user: sets deleted_at, so sign-in is refused (USER_DELETED), and revokes their refresh sessions; the account stays, so the rows the user wrote keep naming them (STATBUS-309, 5vkk2h). For a user who left traces, where public.user_delete refuses. SECURITY INVOKER on purpose: the admin_all_access RLS policy is the admin gate, and a DEFINER function would bypass it. Adds no guard logic: the triggers own the rules. public.user_restore undoes it.';

GRANT EXECUTE ON FUNCTION public.user_deactivate(integer) TO authenticated;

-- What refers to a user: every row of a table with a foreign key to auth.user, except the tables that are the
-- user's own and go with them (ON DELETE CASCADE: sessions, api keys, access grants). Read from the catalog, so
-- a table added later that refers to a user is counted without changing this function.
CREATE FUNCTION public.user_traces(p_user_id integer)
RETURNS TABLE(trace_table text, trace_rows bigint)
LANGUAGE plpgsql
STABLE
AS $user_traces$
DECLARE
    _reference record;
    _rows bigint;
BEGIN
    FOR _reference IN
        SELECT c.conrelid::regclass AS table_name, a.attname AS column_name
          FROM pg_constraint AS c
          JOIN pg_attribute AS a ON a.attrelid = c.conrelid AND a.attnum = ANY (c.conkey)
         WHERE c.confrelid = 'auth.user'::regclass
           AND c.contype = 'f'
           AND c.confdeltype <> 'c'
         ORDER BY c.conrelid::regclass::text, a.attname
    LOOP
        EXECUTE format($sql$SELECT count(*) FROM %1$s WHERE %2$I = $1$sql$,
                       _reference.table_name /* %1$s */, _reference.column_name /* %2$I */)
           INTO _rows
          USING p_user_id;
        IF _rows > 0 THEN
            trace_table := _reference.table_name::text;
            trace_rows := _rows;
            RETURN NEXT;
        END IF;
    END LOOP;
END;
$user_traces$;

COMMENT ON FUNCTION public.user_traces(integer) IS
'The rows in the register that refer to a user, one row per table with its count: every table with a foreign key to auth.user, except the user''s own rows that are deleted with them (sessions, api keys, access grants). A user with no traces can be deleted for good; a user with traces can only be deactivated (5vkk2h). Counts what the caller can see: run as an admin, which sees every row.';

GRANT EXECUTE ON FUNCTION public.user_traces(integer) TO authenticated;

-- One Delete: the user is removed when they left no traces; otherwise nothing changes and the traces are named,
-- so the admin page can offer public.user_deactivate.
CREATE FUNCTION public.user_delete(p_user_id integer)
RETURNS TABLE(outcome text, trace_table text, trace_rows bigint)
LANGUAGE plpgsql
AS $user_delete$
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
$user_delete$;

COMMENT ON FUNCTION public.user_delete(integer) IS
'Deletes a user for good when they left no traces (public.user_traces): the account goes, with their sessions, api keys and access grants, and their login role (5vkk2h). A user who left traces is not changed: one row per table names what refers to them (outcome has_traces), and public.user_deactivate is the way to remove their access. Returns outcome deleted, or no row when there is no such user the caller may see. SECURITY INVOKER on purpose: the admin_all_access RLS policy is the admin gate. The triggers own the rules (self, last admin).';

GRANT EXECUTE ON FUNCTION public.user_delete(integer) TO authenticated;

COMMENT ON FUNCTION public.user_restore(integer) IS
'Clears deleted_at, restoring a deactivated user (STATBUS-309, 5vkk2h: undoes public.user_deactivate). SECURITY INVOKER, same reasoning as user_deactivate.';

END;
