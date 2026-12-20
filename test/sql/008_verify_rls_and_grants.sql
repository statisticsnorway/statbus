-- This test verifies that all public tables have RLS enabled and all public
-- views have proper grants. It also generates the security report at
-- doc/db-security-report.md.
--
-- When a developer adds a new table without RLS, this test fails and the
-- diff shows exactly which table is missing and the fix command to add
-- to their migration.
--
-- Additional checks:
--   A. SECURITY DEFINER function registry — any unlisted function fails
--   B. View security_invoker check — missing security_invoker on non-exempt views
--   C. Duplicate policy detection — same (command, role) on one table
--   D. search_path check on SECURITY DEFINER — missing SET search_path
--   E. RLS policies subquerying other tables must have SELECT granted to
--      authenticated on the referenced table. Without this GRANT the planner
--      errors with "permission denied for table X" before RLS evaluation,
--      because PostgreSQL ORs all permissive policies that match any
--      inherited role membership and must read every referenced table.
--   F. Policy-vs-GRANT matching — every CREATE POLICY ... FOR <cmd> TO <role>
--      must be paired with a matching table-level GRANT for the implied
--      privilege(s). FOR ALL expands to {SELECT, INSERT, UPDATE, DELETE}.
--      Without the GRANT the role is rejected at the privilege layer with
--      "permission denied for table X" before RLS ever runs — the policy
--      clearance becomes a silent no-op (see RC: postal-region work).
--   G. FORCE-RLS lockdown registry — tables registered as FORCE-RLS
--      lockdowns (auth.secrets) must keep relforcerowsecurity; any
--      unregistered table that has FORCE fails. Catches a silent
--      NO FORCE regression that Check 1 (ENABLE-only, public-only) and
--      doc/db cannot see.

-- Turn off decorative output for clean markdown generation
\t
\a

-- Create the docs directory if it doesn't exist
\! mkdir -p doc/db

CREATE OR REPLACE FUNCTION public.generate_doc_db_security_report(
    OUT doc TEXT,
    OUT verification TEXT
)
LANGUAGE plpgsql AS $generate_doc_db_security_report$
DECLARE
    v_doc TEXT := '';
    v_problems TEXT[] := ARRAY[]::text[];
    v_rec RECORD;
    v_policy_str TEXT;
    v_grant_str TEXT;
    v_role_name TEXT;
    v_privilege_name TEXT;
    v_required_roles TEXT[] := ARRAY['authenticated', 'regular_user', 'admin_user'];
    v_required_privileges TEXT[];  -- Set per-view based on insertability
    -- Tables that are intentionally exempt from RLS because they are internal
    -- staging/working tables not exposed via PostgREST.
    v_exempt_tables TEXT[] := ARRAY[
        'statistical_history_facet_delta_staging',
        'statistical_unit_facet_dirty_hash_slots',
        'statistical_unit_facet_staging',
        'statistical_unit_staging'
    ];
    -- Views with intentionally non-standard grant patterns.
    -- public.user: security_barrier view, user creation via user_create() function,
    --   only authenticated has SELECT, specific column UPDATE grants.
    v_exempt_views TEXT[] := ARRAY[
        'user'
    ];

    -- === SECURITY DEFINER Registry ===
    -- Every SECURITY DEFINER function must be listed here with justification.
    -- Unlisted functions cause a test failure.

    -- Authentication & Sessions: Access auth.secrets (force-RLS, zero policies),
    -- auth.user (RLS), session management
    v_auth_session_funcs TEXT[] := ARRAY[
        'auth.auto_create_api_token_on_confirmation',
        'auth.check_api_key_revocation',
        'auth.cleanup_expired_sessions',
        'auth.drop_user_role',
        'auth.generate_api_key_token',
        'auth.jwt_verify',
        'auth.sync_user_credentials_and_roles',
        'public.auth_expire_access_keep_refresh',
        'public.auth_status',
        'public.list_active_sessions',
        'public.login',
        'public.logout',
        'public.refresh',
        'public.revoke_session'
    ];

    -- Import System: DDL (CREATE/DROP TABLE), session context manipulation
    v_import_funcs TEXT[] := ARRAY[
        'admin.import_job_cleanup',
        'admin.import_job_generate',
        'admin.import_job_state_file_columns',
        'admin.set_optimal_import_session_settings',
        'import.process_power_group_link',
        'public.get_import_job_progress'
    ];

    -- Worker/Derive Pipeline: Write to RLS-protected tables, DDL, worker orchestration
    v_worker_funcs TEXT[] := ARRAY[
        'admin.disable_temporal_triggers',
        'admin.enable_temporal_triggers',
        'worker.derive_statistical_history_facet_delta',
        'worker.derive_statistical_history_facet_delta_partition',
        'worker.derive_reports',
        'worker.derive_reports_phase',
        'worker.derive_statistical_unit',
        'worker.derive_units_phase',
        'worker.derive_statistical_unit_facet',
        'worker.derive_statistical_unit_facet_partition',
        'worker.derive_quality',
        'worker.derive_quality_partition',
        'worker.derive_used_tables',
        'worker.statistical_history_facet_delta_reduce',
        'worker.notify_task_changed',
        'worker.statistical_unit_facet_reduce',
        'worker.statistical_unit_flush_staging',
        'worker.statistical_unit_refresh_batch',
        -- Command palette "Recalculate all": admins enqueue the full derive
        -- (worker.enqueue_derive_statistical_unit_all) on a queue application
        -- roles cannot write. EXECUTE is granted to admin_user only (test 394).
        'public.recalculate_all'
    ];

    -- Derived Table Refresh: Bulk DELETE+INSERT on RLS-protected tables
    v_derive_funcs TEXT[] := ARRAY[
        'public.activity_category_used_derive',
        'public.data_source_used_derive',
        'public.region_used_derive',
        'public.sector_used_derive'
    ];

    -- Drilldown Functions: Performance — avoid RLS evaluation on large read-only queries
    v_drilldown_funcs TEXT[] := ARRAY[
        'public.statistical_history_drilldown',
        'public.statistical_unit_facet_drilldown'
    ];

    -- GraphQL Schema: Access graphql schema sequence (no grants to non-postgres)
    v_graphql_funcs TEXT[] := ARRAY[
        'graphql.get_schema_version',
        'graphql.increment_schema_version'
    ];

    -- Lifecycle Callbacks: Trigger functions calling DDL procedures or enqueuing worker tasks
    v_lifecycle_funcs TEXT[] := ARRAY[
        'lifecycle_callbacks.cleanup_and_generate',
        'public.generate_power_ident',
        -- w79490: unit photo cleanup. Trigger functions that note a photo a unit row
        -- stopped referring to in admin.image_released (no grants) and delete it at
        -- commit when no unit refers to it; they only ever delete an unreferenced photo.
        'public.image_drop_released',
        'public.image_note_released',
        -- vhz18x: reset to factory defaults restores shipped rows, which admin.shipped_row_guard
        -- refuses to a writer under RLS. Executable by admin_user only.
        'public.reset',
        -- hzxry8: stopping an import job ends the worker's backend running its step
        -- (pg_terminate_backend) and removes its worker.tasks; it checks itself that the
        -- caller made the job or is an admin.
        'public.import_job_stop',
        -- tvnn99: analysing a job again drops and makes again its upload and data tables
        -- (admin.import_job_generate) and states its file columns; it checks itself that the
        -- caller made the job or is an admin, and that the job waits for review or its analysis failed.
        'public.import_job_analyse_again'
    ];

    -- Upgrade: Trigger functions and RPC for upgrade service notifications
    v_upgrade_funcs TEXT[] := ARRAY[
        -- STATBUS-452: exact-SHA public read metadata only. SECURITY DEFINER
        -- bypasses upgrade RLS so anon can resolve artifact-owned provenance
        -- without access to upgrade history or any lifecycle mutation.
        'public.release_identity',
        -- STATBUS-355: public four-column read model for the footer. SECURITY
        -- DEFINER intentionally bypasses upgrade RLS so anon can resolve the
        -- installed commit without gaining access to upgrade history.
        'public.running_identity',
        'public.upgrade_notify_daemon',
        'public.upgrade_notify_frontend',
        'public.upgrade_request_check',
        -- STATBUS-154: AFTER UPDATE trigger fn that appends to public.upgrade_state_log
        -- on every state / recovery_parked_at change. SECURITY DEFINER so the INSERT
        -- lands regardless of the writing role (the trigger sees Go, the supersede
        -- procedure, and step-table psql writers alike).
        'public.upgrade_state_log_capture'
    ];

    -- Combined registry (excluding sql_saga which is matched by schema)
    v_all_registered_funcs TEXT[];

    -- Views exempt from security_invoker requirement
    -- Extension views, sql_saga internal views, public.user (security_barrier)
    v_invoker_exempt_views TEXT[] := ARRAY[
        'hypopg_hidden_indexes',
        'hypopg_list_indexes',
        'pg_stat_monitor',
        'pg_stat_statements',
        'pg_stat_statements_info',
        'user'
    ];

    -- Tables that MUST keep FORCE ROW LEVEL SECURITY — the owner (and
    -- SECURITY DEFINER functions, which run as the owner) are subject to RLS,
    -- not exempt from it. Format: 'schema.table'. Justify every entry:
    --   auth.secrets — FORCE + zero policies locks the JWT signing secret to
    --     a BYPASSRLS/superuser path; without FORCE, any SECURITY DEFINER
    --     function (running as the table owner) could read it.
    v_force_rls_lockdown TEXT[] := ARRAY[
        'auth.secrets'
    ];
BEGIN
    -- Build combined registry
    v_all_registered_funcs :=
        v_auth_session_funcs ||
        v_import_funcs ||
        v_worker_funcs ||
        v_derive_funcs ||
        v_drilldown_funcs ||
        v_graphql_funcs ||
        v_lifecycle_funcs ||
        v_upgrade_funcs;

    -- ========== Generate Documentation ==========

    v_doc := '# StatBus Database Security Report

This document is automatically generated by `test/sql/008_verify_rls_and_grants.sql`. Do not edit it manually.

## Database Roles

| Role | Purpose |
|------|---------|
| `postgres` | Superuser, owns all objects |
| `authenticator` | PostgREST connects as this role, then switches via JWT |
| `anon` | Unauthenticated requests (very limited access) |
| `authenticated` | Base role for all logged-in users (SELECT on most tables) |
| `regular_user` | Standard user — can read most tables, edit core business data |
| `restricted_user` | User with region/activity restrictions applied via RLS |
| `admin_user` | Full access to all tables |
| `super_user` | Administrative operations |
| `notify_reader` | Can read notifications (used by worker) |

## Row Level Security (RLS)

All public tables must have RLS enabled. RLS policies control which rows
each role can see and modify.
';

    -- === Public Tables with RLS ===
    v_doc := v_doc || E'\n### Public Tables\n\n';

    FOR v_rec IN
        SELECT c.relname AS table_name,
               c.relrowsecurity AS has_rls
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        WHERE n.nspname = 'public'
          AND c.relkind = 'r'
        ORDER BY c.relname
    LOOP
        IF v_rec.has_rls THEN
            -- Get policies for this table
            SELECT string_agg(
                format('`%s` (%s → %s)',
                    pol.polname,
                    CASE pol.polcmd
                        WHEN 'r' THEN 'SELECT'
                        WHEN 'a' THEN 'INSERT'
                        WHEN 'w' THEN 'UPDATE'
                        WHEN 'd' THEN 'DELETE'
                        WHEN '*' THEN 'ALL'
                    END,
                    COALESCE(
                        NULLIF(array_to_string(
                            ARRAY(SELECT rolname FROM pg_roles WHERE oid = ANY(pol.polroles) ORDER BY rolname),
                            ', '
                        ), ''),
                        'PUBLIC'
                    )
                ),
                ', ' ORDER BY pol.polname
            )
            INTO v_policy_str
            FROM pg_policy pol
            JOIN pg_class pc ON pol.polrelid = pc.oid
            JOIN pg_namespace pn ON pc.relnamespace = pn.oid
            WHERE pn.nspname = 'public'
              AND pc.relname = v_rec.table_name;

            v_doc := v_doc || format(E'- **`%s`** — RLS ON\n', v_rec.table_name);
            IF v_policy_str IS NOT NULL THEN
                v_doc := v_doc || format(E'  - Policies: %s\n', v_policy_str);
            END IF;
        ELSE
            IF v_rec.table_name = ANY(v_exempt_tables) THEN
                v_doc := v_doc || format(E'- **`%s`** — RLS OFF (exempt: internal staging table)\n', v_rec.table_name);
            ELSE
                v_doc := v_doc || format(E'- **`%s`** — **RLS OFF** ⚠️\n', v_rec.table_name);
            END IF;
        END IF;
    END LOOP;

    -- === Non-public schema tables with RLS ===
    v_doc := v_doc || E'\n### Non-Public Schema Tables with RLS\n\n';

    FOR v_rec IN
        SELECT n.nspname AS schema_name,
               c.relname AS table_name,
               c.relrowsecurity AS has_rls
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        WHERE n.nspname IN ('auth', 'db', 'worker', 'import', 'lifecycle_callbacks')
          AND c.relkind = 'r'
          AND c.relrowsecurity
        ORDER BY n.nspname, c.relname
    LOOP
        SELECT string_agg(
            format('`%s` (%s → %s)',
                pol.polname,
                CASE pol.polcmd
                    WHEN 'r' THEN 'SELECT'
                    WHEN 'a' THEN 'INSERT'
                    WHEN 'w' THEN 'UPDATE'
                    WHEN 'd' THEN 'DELETE'
                    WHEN '*' THEN 'ALL'
                END,
                COALESCE(
                    NULLIF(array_to_string(
                        ARRAY(SELECT rolname FROM pg_roles WHERE oid = ANY(pol.polroles) ORDER BY rolname),
                        ', '
                    ), ''),
                    'PUBLIC'
                )
            ),
            ', ' ORDER BY pol.polname
        )
        INTO v_policy_str
        FROM pg_policy pol
        JOIN pg_class pc ON pol.polrelid = pc.oid
        JOIN pg_namespace pn ON pc.relnamespace = pn.oid
        WHERE pn.nspname = v_rec.schema_name
          AND pc.relname = v_rec.table_name;

        v_doc := v_doc || format(E'- **`%s.%s`** — RLS ON\n', v_rec.schema_name, v_rec.table_name);
        IF v_policy_str IS NOT NULL THEN
            v_doc := v_doc || format(E'  - Policies: %s\n', v_policy_str);
        END IF;
    END LOOP;

    -- === View Grants ===
    v_doc := v_doc || E'\n## View Grants\n\nPublic views (excluding `*__for_portion_of_valid`) must have SELECT granted to\n`authenticated`, `regular_user`, and `admin_user`. Insertable views (simple\nauto-updatable) also require INSERT.\n\n';

    FOR v_rec IN
        SELECT c.relname AS view_name
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        WHERE n.nspname = 'public'
          AND c.relkind = 'v'
          AND c.relname NOT LIKE '%__for_portion_of_valid'
        ORDER BY c.relname
    LOOP
        -- Build grant summary for this view
        SELECT string_agg(
            format('%s: %s', r.rolname, privs.privlist),
            '; ' ORDER BY r.rolname
        )
        INTO v_grant_str
        FROM (VALUES ('authenticated'), ('regular_user'), ('admin_user')) AS roles(rolname)
        JOIN pg_roles r ON r.rolname = roles.rolname
        CROSS JOIN LATERAL (
            SELECT string_agg(priv, ', ' ORDER BY priv) AS privlist
            FROM (
                SELECT 'SELECT' AS priv
                WHERE has_table_privilege(r.oid, format('public.%I', v_rec.view_name)::regclass, 'SELECT')
                UNION ALL
                SELECT 'INSERT'
                WHERE has_table_privilege(r.oid, format('public.%I', v_rec.view_name)::regclass, 'INSERT')
                UNION ALL
                SELECT 'UPDATE'
                WHERE has_table_privilege(r.oid, format('public.%I', v_rec.view_name)::regclass, 'UPDATE')
                UNION ALL
                SELECT 'DELETE'
                WHERE has_table_privilege(r.oid, format('public.%I', v_rec.view_name)::regclass, 'DELETE')
            ) sub
        ) privs
        WHERE privs.privlist IS NOT NULL;

        v_doc := v_doc || format(E'- **`%s`**', v_rec.view_name);
        IF v_grant_str IS NOT NULL THEN
            v_doc := v_doc || format(E': %s', v_grant_str);
        ELSE
            v_doc := v_doc || E': **NO GRANTS** ⚠️';
        END IF;
        v_doc := v_doc || E'\n';
    END LOOP;

    -- === SECURITY DEFINER Functions ===
    v_doc := v_doc || E'\n## SECURITY DEFINER Functions\n\nFunctions that bypass RLS by executing as the function owner. Each must be\nregistered in the test with justification.\n\n';

    v_doc := v_doc || E'### Authentication & Sessions\n\nAccess `auth.secrets` (force-RLS, zero policies), `auth.user` (RLS), session management.\n\n';
    FOR v_rec IN
        SELECT unnest(v_auth_session_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### Import System\n\nDDL (CREATE/DROP TABLE), session context manipulation.\n\n';
    FOR v_rec IN
        SELECT unnest(v_import_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### Worker/Derive Pipeline\n\nWrite to RLS-protected tables, DDL, worker orchestration.\n\n';
    FOR v_rec IN
        SELECT unnest(v_worker_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### Derived Table Refresh\n\nBulk DELETE+INSERT on RLS-protected tables.\n\n';
    FOR v_rec IN
        SELECT unnest(v_derive_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### Drilldown Functions\n\nPerformance: avoid RLS evaluation on large read-only queries.\n\n';
    FOR v_rec IN
        SELECT unnest(v_drilldown_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### GraphQL Schema\n\nAccess `graphql` schema sequence (no grants to non-postgres).\n\n';
    FOR v_rec IN
        SELECT unnest(v_graphql_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### Lifecycle Callbacks\n\nTrigger calling DDL procedures.\n\n';
    FOR v_rec IN
        SELECT unnest(v_lifecycle_funcs) AS func_name ORDER BY 1
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    v_doc := v_doc || E'\n### sql_saga\n\nDDL operations (CREATE/ALTER/DROP on tables, views, triggers). Matched by schema.\n\n';
    FOR v_rec IN
        SELECT format('%s.%s', n.nspname, p.proname) AS func_name
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE p.prosecdef = true AND n.nspname = 'sql_saga'
        ORDER BY p.proname
    LOOP
        v_doc := v_doc || format(E'- `%s`\n', v_rec.func_name);
    END LOOP;

    -- ========== Verification ==========

    -- Check 1: Public tables without RLS (excluding exempt tables)
    FOR v_rec IN
        SELECT c.relname AS table_name
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        WHERE n.nspname = 'public'
          AND c.relkind = 'r'
          AND NOT c.relrowsecurity
          AND c.relname <> ALL(v_exempt_tables)
        ORDER BY c.relname
    LOOP
        -- Suggest edit if table looks like a core business table, read otherwise
        IF v_rec.table_name IN ('establishment', 'legal_unit', 'enterprise',
                                'power_group', 'legal_relationship', 'activity', 'contact',
                                'location', 'person', 'person_for_unit',
                                'stat_for_unit', 'image', 'external_ident',
                                'tag_for_unit', 'unit_notes') THEN
            v_problems := array_append(v_problems,
                format('MISSING RLS: public.%s — fix with: SELECT admin.add_rls_regular_user_can_edit(''public.%s'');',
                    v_rec.table_name, v_rec.table_name));
        ELSE
            v_problems := array_append(v_problems,
                format('MISSING RLS: public.%s — fix with: SELECT admin.add_rls_regular_user_can_read(''public.%s'');',
                    v_rec.table_name, v_rec.table_name));
        END IF;
    END LOOP;

    -- Check 2: Public views without proper grants (excluding exempt views)
    -- All views need SELECT; only insertable views also need INSERT.
    FOR v_rec IN
        SELECT c.relname AS view_name,
               iv.is_insertable_into = 'YES' AS is_insertable
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        LEFT JOIN information_schema.views iv
          ON iv.table_schema = 'public' AND iv.table_name = c.relname
        WHERE n.nspname = 'public'
          AND c.relkind = 'v'
          AND c.relname NOT LIKE '%__for_portion_of_valid'
          AND c.relname <> ALL(v_exempt_views)
        ORDER BY c.relname
    LOOP
        IF v_rec.is_insertable THEN
            v_required_privileges := ARRAY['SELECT', 'INSERT'];
        ELSE
            v_required_privileges := ARRAY['SELECT'];
        END IF;

        FOREACH v_role_name IN ARRAY v_required_roles
        LOOP
            FOREACH v_privilege_name IN ARRAY v_required_privileges
            LOOP
                IF NOT has_table_privilege(
                    v_role_name,
                    format('public.%I', v_rec.view_name)::regclass,
                    v_privilege_name
                ) THEN
                    v_problems := array_append(v_problems,
                        format('MISSING GRANT: %s on public.%s for %s — fix with: GRANT %s ON public.%s TO %s;',
                            v_privilege_name, v_rec.view_name, v_role_name,
                            v_privilege_name, v_rec.view_name, v_role_name));
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;

    -- Check 3 (A): Unlisted SECURITY DEFINER functions
    FOR v_rec IN
        SELECT format('%s.%s', n.nspname, p.proname) AS func_name
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE p.prosecdef = true
          AND n.nspname <> 'sql_saga'  -- sql_saga matched by schema
          AND format('%s.%s', n.nspname, p.proname) <> ALL(v_all_registered_funcs)
        ORDER BY n.nspname, p.proname
    LOOP
        v_problems := array_append(v_problems,
            format('UNLISTED SECURITY DEFINER: %s — add to registry in test/sql/008_verify_rls_and_grants.sql',
                v_rec.func_name));
    END LOOP;

    -- Check 4 (B): Views missing security_invoker (excluding exempt views and __for_portion_of_valid)
    FOR v_rec IN
        SELECT c.relname AS view_name
        FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON c.relnamespace = n.oid
        WHERE n.nspname = 'public'
          AND c.relkind = 'v'
          AND c.relname NOT LIKE '%__for_portion_of_valid'
          AND c.relname <> ALL(v_invoker_exempt_views)
          AND NOT COALESCE(
              (SELECT option_value::boolean
               FROM pg_options_to_table(c.reloptions)
               WHERE option_name = 'security_invoker'),
              false)
        ORDER BY c.relname
    LOOP
        v_problems := array_append(v_problems,
            format('MISSING SECURITY_INVOKER: public.%s — fix with: ALTER VIEW public.%s SET (security_invoker = on);',
                v_rec.view_name, v_rec.view_name));
    END LOOP;

    -- Check 5 (C): Duplicate policies (same table, command, role)
    FOR v_rec IN
        SELECT p.schemaname, p.tablename, p.cmd,
               r.rolname AS role_name,
               count(*) AS policy_count,
               string_agg(p.policyname, ', ' ORDER BY p.policyname) AS policy_names
        FROM pg_policies p
        CROSS JOIN LATERAL unnest(p.roles::text[]) AS r(rolname)
        WHERE p.schemaname = 'public'
        GROUP BY p.schemaname, p.tablename, p.cmd, r.rolname
        HAVING count(*) > 1
        ORDER BY p.tablename, p.cmd, r.rolname
    LOOP
        v_problems := array_append(v_problems,
            format('DUPLICATE POLICY: public.%s has %s policies for %s/%s: %s',
                v_rec.tablename, v_rec.policy_count, v_rec.cmd, v_rec.role_name, v_rec.policy_names));
    END LOOP;

    -- Check 6 (D): SECURITY DEFINER functions without SET search_path (excluding sql_saga)
    FOR v_rec IN
        SELECT format('%s.%s', n.nspname, p.proname) AS func_name
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE p.prosecdef = true
          AND n.nspname <> 'sql_saga'
          AND NOT EXISTS (
              SELECT 1
              FROM unnest(p.proconfig) AS cfg
              WHERE cfg LIKE 'search_path=%'
          )
        ORDER BY n.nspname, p.proname
    LOOP
        v_problems := array_append(v_problems,
            format('MISSING SEARCH_PATH: %s — SECURITY DEFINER without SET search_path is a privilege escalation risk',
                v_rec.func_name));
    END LOOP;

    -- Check 7 (E): RLS policies that subquery another table must have SELECT
    -- granted to `authenticated` on the referenced table.
    --
    -- Why: pg_depend records every table referenced inside a policy's
    -- USING/WITH CHECK expression (deptype 'n', refclassid 'pg_class').
    -- PostgreSQL ORs all permissive policies that apply to any role the active
    -- session role inherits from, so the planner must read every referenced
    -- table — even if the inheriting role has its own short-circuiting
    -- USING (true) policy. Without GRANT SELECT, the query errors at planning
    -- time with "permission denied for table <referenced>". Per-user roles
    -- (created by user_create) inherit `authenticated`, so granting there is
    -- the canonical fix.
    FOR v_rec IN
        SELECT DISTINCT pol.polname,
               polc.relname AS table_with_policy,
               refn.nspname AS ref_schema,
               refc.relname AS ref_table
        FROM pg_policy pol
        JOIN pg_depend dep
          ON dep.objid = pol.oid
         AND dep.classid = 'pg_policy'::regclass
         AND dep.refclassid = 'pg_class'::regclass
         AND dep.refobjid <> pol.polrelid
        JOIN pg_class refc ON refc.oid = dep.refobjid
        JOIN pg_namespace refn ON refn.oid = refc.relnamespace
        JOIN pg_class polc ON polc.oid = pol.polrelid
        JOIN pg_namespace poln ON poln.oid = polc.relnamespace
        WHERE poln.nspname = 'public'
          AND refc.relkind = 'r'  -- only ordinary tables (skip views/seqs)
        ORDER BY polc.relname, pol.polname, refn.nspname, refc.relname
    LOOP
        IF NOT has_table_privilege(
            'authenticated',
            format('%I.%I', v_rec.ref_schema, v_rec.ref_table)::regclass,
            'SELECT'
        ) THEN
            v_problems := array_append(v_problems,
                format('MISSING GRANT FOR RLS: policy %s on public.%s subqueries %s.%s but authenticated lacks SELECT — fix with: GRANT SELECT ON %I.%I TO authenticated;',
                    v_rec.polname, v_rec.table_with_policy,
                    v_rec.ref_schema, v_rec.ref_table,
                    v_rec.ref_schema, v_rec.ref_table));
        END IF;
    END LOOP;

    -- Check 8 (F): Policy-vs-GRANT matching.
    --
    -- Every CREATE POLICY ... FOR <cmd> TO <role> implies the role needs the
    -- matching table-level GRANT to actually exercise it. Without the GRANT,
    -- the role is rejected at the privilege layer with `permission denied for
    -- table <name>` BEFORE RLS ever evaluates — making the policy clearance a
    -- silent no-op. Past instances of this gap caused real bugs (test 323
    -- surfaced four of them at once: admin_user on region_access &
    -- activity_category_access, restricted_user on location & activity).
    --
    -- The check expands `FOR ALL` into the four DML privileges (SELECT, INSERT,
    -- UPDATE, DELETE) and asserts each role/privilege pair has the matching
    -- GRANT. The implicit PUBLIC role is excluded.
    FOR v_rec IN
        WITH policy_requirements AS (
            SELECT DISTINCT
                schemaname, tablename,
                unnest(roles) AS role_name,
                unnest(CASE cmd
                       WHEN 'ALL' THEN ARRAY['SELECT','INSERT','UPDATE','DELETE']
                       ELSE ARRAY[cmd] END) AS req_priv
            FROM pg_policies
            WHERE schemaname = 'public'
        )
        SELECT pr.tablename AS table_name,
               pr.role_name,
               pr.req_priv AS missing_privilege
        FROM policy_requirements pr
        LEFT JOIN information_schema.role_table_grants rg
            ON  rg.table_schema   = pr.schemaname
            AND rg.table_name     = pr.tablename
            AND rg.grantee        = pr.role_name
            AND rg.privilege_type = pr.req_priv
        WHERE rg.grantee IS NULL
          AND pr.role_name NOT IN ('public')
        ORDER BY pr.tablename, pr.role_name, pr.req_priv
    LOOP
        v_problems := array_append(v_problems,
            format('MISSING POLICY GRANT: role %s has CREATE POLICY clearance on public.%s but no %s GRANT — fix with: GRANT %s ON public.%I TO %I;',
                v_rec.role_name, v_rec.table_name, v_rec.missing_privilege,
                v_rec.missing_privilege, v_rec.table_name, v_rec.role_name));
    END LOOP;

    -- Check 9 (G): FORCE ROW LEVEL SECURITY lockdown registry.
    --
    -- A table can ENABLE RLS yet still be fully readable by its owner — and
    -- SECURITY DEFINER functions run AS the owner. FORCE RLS removes that
    -- exemption: the owner is subject to RLS too. The canonical case is
    -- auth.secrets: FORCE + zero policies = default-deny for everyone,
    -- including the owner, so the JWT signing secret is reachable only via a
    -- BYPASSRLS/superuser path. Dropping FORCE (ALTER TABLE ... NO FORCE ROW
    -- LEVEL SECURITY — a one-line migration) would silently expose the secret
    -- to every definer function. Check 1 inspects relrowsecurity (ENABLE) on
    -- public tables only, so this regression is invisible to it and to
    -- doc/db. Guard it two-way, mirroring the SECURITY DEFINER registry (A):
    --   (1) every registered lockdown table MUST have relforcerowsecurity;
    --   (2) every table that HAS relforcerowsecurity MUST be registered,
    --       so adding FORCE anywhere forces a blessed registry entry.
    -- Bless = add to v_force_rls_lockdown with a reason; the audit trail is
    -- `git log -p test/sql/008_verify_rls_and_grants.sql`.

    -- (1) registered lockdown table missing FORCE (or absent)
    FOR v_rec IN
        SELECT reg.tbl
        FROM unnest(v_force_rls_lockdown) AS reg(tbl)
        WHERE NOT EXISTS (
            SELECT 1
            FROM pg_class c
            JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind = 'r'
              AND c.relforcerowsecurity
              AND format('%s.%s', n.nspname, c.relname) = reg.tbl
        )
        ORDER BY reg.tbl
    LOOP
        v_problems := array_append(v_problems,
            format('MISSING FORCE RLS: %s — lockdown table must FORCE RLS so the owner (and SECURITY DEFINER functions) are subject to its policies; fix with: ALTER TABLE %s FORCE ROW LEVEL SECURITY;',
                v_rec.tbl, v_rec.tbl));
    END LOOP;

    -- (2) unregistered table that HAS FORCE
    FOR v_rec IN
        SELECT format('%s.%s', n.nspname, c.relname) AS qname
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE c.relkind = 'r'
          AND c.relforcerowsecurity
          AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
          AND format('%s.%s', n.nspname, c.relname) <> ALL(v_force_rls_lockdown)
        ORDER BY 1
    LOOP
        v_problems := array_append(v_problems,
            format('UNREGISTERED FORCE RLS: %s — has FORCE ROW LEVEL SECURITY but is not in the v_force_rls_lockdown registry; add it (with justification) in test/sql/008_verify_rls_and_grants.sql, or remove FORCE if unintended',
                v_rec.qname));
    END LOOP;

    -- Build verification output
    IF array_length(v_problems, 1) > 0 THEN
        verification := array_to_string(v_problems, E'\n');
    ELSE
        verification := 'OK: All tables have RLS and all views have grants';
    END IF;

    doc := v_doc;
END;
$generate_doc_db_security_report$;

-- Generate the documentation and capture the output
SELECT * FROM public.generate_doc_db_security_report() \gset

-- STATBUS-278: write to a results-side artifact (gitignored), never the
-- tracked doc/db-security-report.md directly — a test observes and
-- asserts, it must not mutate the repository. Same category correction,
-- same shape as test/sql/016_generate_typescript_types_from_db.sql.
\o test/results/008_db-security-report.md
SELECT :'doc';
\o

-- Compare against the committed file; fail loudly on any disagreement.
-- Remedy on a genuine mismatch: review test/results/008_db-security-report.md,
-- and if it's correct, `cp` it over doc/db-security-report.md and commit.
DO $$
DECLARE
    v_generated text := pg_read_file('/statbus/test/results/008_db-security-report.md');
    v_committed text := pg_read_file('/statbus/doc/db-security-report.md');
BEGIN
    IF v_generated IS DISTINCT FROM v_committed THEN
        RAISE EXCEPTION E'STALE GENERATED FILE: doc/db-security-report.md\n  Live-schema generation disagrees with the committed file (generated % bytes, committed % bytes).\n  Fix: review test/results/008_db-security-report.md and, if correct, cp it over doc/db-security-report.md and commit.',
            length(v_generated), length(v_committed);
    END IF;
END $$;

-- Clean up the function
DROP FUNCTION public.generate_doc_db_security_report();

-- Turn decorative output back on for the test result
\t
\a

-- Confirm doc generation
SELECT 'Security report generated in doc/db-security-report.md' AS result;

-- Output the verification result (this is what the test compares)
SELECT :'verification';
