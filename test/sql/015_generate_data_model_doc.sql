-- This test script generates a markdown summary of the database schema.
-- It is inspired by tests that generate other documentation files.
--
-- STATBUS-278: the output goes to a results-side artifact (gitignored),
-- never directly to the tracked doc/data-model.md — a test observes and
-- asserts, it must not mutate the repository. See 016's header comment
-- (test/sql/016_generate_typescript_types_from_db.sql) for the full
-- category-correction rationale; same shape here. The generated content is
-- compared against the committed doc/data-model.md below, failing loudly
-- on any disagreement.

-- Turn off all decorative output for clean markdown
\t
\a

-- Create the docs directory if it doesn't exist
\! mkdir -p doc

CREATE OR REPLACE FUNCTION public.generate_data_model_summary(OUT markdown TEXT, OUT undocumented TEXT)
LANGUAGE plpgsql AS $generate_data_model_summary$
DECLARE
    v_markdown TEXT := '';
    v_section_record RECORD;
    v_entity_data JSONB;
    v_columns_str TEXT;
    v_fks_str TEXT;
    v_extras_str TEXT;
    v_is_temporal BOOLEAN;
    v_entity_type TEXT;
    v_documented_entities JSONB := '[]'::jsonb;
    v_undocumented_str TEXT;
    v_pattern_data JSONB;
    v_helper_patterns JSONB := '[
        {"pattern": "%_upload", "description": "Stores raw data from user file uploads for an import job. Transient."},
        {"pattern": "%_data", "description": "Intermediate data table for an import job, holding source data and analysis results. Transient."},
        {"pattern": "%_def", "description": "The definition of a view, often used as a building block for other views."},
        {"pattern": "%_used", "description": "Views showing distinct classification values currently in use."},
        {"pattern": "%_used_row", "description": "The classification rows statistical units use, as ids the worker derives; the matching `_used` view reads their current names."},
        {"pattern": "%_enabled", "description": "Views listing all enabled classification codes (system-defined + custom)."},
        {"pattern": "%_custom", "description": "Writable views for inserting new custom classification codes."},
        {"pattern": "%_system", "description": "Writable views for inserting new system-defined classification codes (typically used during initial setup)."},
        {"pattern": "%_ordered", "description": "Views providing a specific sort order for classifications, often for UI display."},
        {"pattern": "%_active", "description": "Views that filter for currently active (temporal) records, e.g. `power_group_active`."},
        {"pattern": "%__for_portion_of_valid", "description": "Helper view created by sql_saga for temporal REST updates (FOR PORTION OF)."},
        {"pattern": "%_custom_only", "description": "Helper view for listing and loading custom classification data, separating it from system-provided data."},
        {"pattern": "%_staging", "description": "Internal staging table for bulk inserts, merged into main table at end of batch processing."},
        {"pattern": "%_factory_default", "description": "The table''s rows as shipped with StatBus, keyed by code; `public.reset()` restores the system rows to them (activity category standards, sectors and legal forms at scope `getting-started`, the /admin customisations at `customisation`). Reset never changes these tables."}
    ]'::jsonb;
    v_enum_record RECORD;
    v_enum_markdown TEXT;
    v_enums_str TEXT;

    -- Define sections and entities within them. This structure is hardcoded to match the desired output.
    -- Every table MUST have a "class" field from: configuration, base_data, link, classification,
    -- reference, derived, asset, transient, infrastructure. Views don't need "class".
    -- The class determines DELETE vs TRUNCATE behavior in public.reset(). See legend in output.
    c_sections CURSOR FOR
    SELECT * FROM (VALUES
        (1, 1, 1, 'Core Statistical Units (Hierarchy)', 'The system revolves around four main statistical units, often with temporal validity (`valid_from`, `valid_after`, `valid_to`):', jsonb_build_array(
            '{"schema": "public", "name": "establishment", "short": "EST", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "legal_unit", "short": "LU", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "enterprise", "short": "EN", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "power_group", "short": "PG", "class": "base_data"}'::jsonb
        )),
        (1, 1, 2, 'Legal Unit Ownership & Control', 'Tables and views for tracking ownership/control relationships between legal units:', jsonb_build_array(
            '{"schema": "public", "name": "legal_relationship", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "power_root", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "power_group_def", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "legal_relationship_cluster", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "power_group_active", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "power_group_membership", "type": "VIEW"}'::jsonb
        )),
        (2, 1, 1, 'Common Links for Core Units (PG, EN, LU, EST)', 'These tables link to any of the four core statistical units:', jsonb_build_array(
            '{"schema": "public", "name": "external_ident", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "image", "class": "asset"}'::jsonb,
            '{"schema": "public", "name": "tag_for_unit", "class": "link"}'::jsonb,
            '{"schema": "public", "name": "unit_notes", "class": "link"}'::jsonb,
            '{"schema": "public", "name": "enterprise_external_idents", "type": "VIEW"}'::jsonb
        )),
        (3, 1, 1, 'Key Supporting Entities & Classifications', NULL, NULL),
        (3, 2, 1, 'Activity', NULL, jsonb_build_array(
            '{"schema": "public", "name": "activity", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "activity_category", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "activity_category_standard", "class": "reference"}'::jsonb,
            '{"schema": "public", "name": "activity_category_isic_v4", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "activity_category_nace_v2_1", "type": "VIEW"}'::jsonb
        )),
        (3, 2, 2, 'Location & Contact', NULL, jsonb_build_array(
            '{"schema": "public", "name": "location", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "contact", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "region", "class": "reference"}'::jsonb,
            '{"schema": "public", "name": "region_version", "class": "reference"}'::jsonb,
            '{"schema": "public", "name": "country", "class": "reference"}'::jsonb,
            '{"schema": "public", "name": "country_view", "type": "VIEW"}'::jsonb
        )),
        (3, 2, 3, 'Persons', NULL, jsonb_build_array(
            '{"schema": "public", "name": "person", "class": "link"}'::jsonb,
            '{"schema": "public", "name": "person_for_unit", "class": "link"}'::jsonb,
            '{"schema": "public", "name": "person_role", "class": "reference"}'::jsonb
        )),
        (3, 2, 4, 'Statistics', NULL, jsonb_build_array(
            '{"schema": "public", "name": "stat_for_unit", "class": "base_data"}'::jsonb,
            '{"schema": "public", "name": "stat_definition", "class": "configuration"}'::jsonb
        )),
        (3, 2, 5, 'General Code/Classification Tables', 'These tables typically store codes, names, and flags for `custom` and `enabled` status.', jsonb_build_array(
            '{"schema": "public", "name": "data_source", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "power_group_type", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "external_ident_type", "class": "configuration"}'::jsonb,
            '{"schema": "public", "name": "external_ident_exemption", "class": "configuration"}'::jsonb,
            '{"schema": "public", "name": "ident_check_function", "type": "VIEW"}'::jsonb,

            '{"schema": "public", "name": "foreign_participation", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "legal_form", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "legal_reorg_type", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "legal_rel_type", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "sector", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "status", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "tag", "class": "classification"}'::jsonb,
            '{"schema": "public", "name": "unit_size", "class": "classification"}'::jsonb
        )),
        (3, 2, 6, 'Enum Definitions', 'Enumerated types used across the schema, with their possible values.', NULL),
        (4, 1, 1, 'Temporal Data & History', E'**Unit existence and record validity.** A unit exists at an instant d iff `COALESCE(birth_date, valid_from) <= d AND (death_date IS NULL OR death_date > d) AND valid_until > d` for the record covering d (STATBUS-460). It is implemented once, as `public.unit_existence_from(valid_from, birth_date)` = `GREATEST(valid_from, birth_date)` and `public.unit_existence_until(valid_until, death_date)` = `LEAST(valid_until, death_date)`: a unit exists at d iff `unit_existence_from <= d < unit_existence_until`, and the temporal primary key guarantees at most one such record per unit. PostgREST exposes it as the computed fields `existence_from` and `existence_until` on `statistical_unit`, `legal_unit` and `establishment` (filter `existence_from=lte.d&existence_until=gt.d`, app helper `app/src/lib/unit-existence.ts`). Every screen that answers \"which units exist at d\" uses it: the Units-over-time chart (`statistical_history`, `statistical_history_facet`, from the deltas of `statistical_history_facet_stock_delta`), the dashboard unit cards (which add `used_for_counting`, giving exactly the chart''s `countable_count`), the Units Missing Region and Units Missing Activity Category cards, the Statistical Units list and its export, and the unit detail pages (`legal_unit_hierarchy`, `establishment_hierarchy`, `statistical_unit_enterprise_id`, `statistical_unit_stats`, `relevant_statistical_units`). A record covering d is not the same as the unit existing at d: a record may be wider than the unit''s life. The Reports drilldown follows the same rule: `statistical_unit_facet` is aggregated by each record''s existence window rather than its record window (STATBUS-475). The import side keeps data consistent with that rule: a unit''s life must overlap the validity period of every record that claims it, so the `date_consistency` import step rejects a row iff `birth_date >= valid_until` or `death_date <= valid_from`. This is overlap, not containment: a birth or death inside the record''s period is legal (STATBUS-461, see doc/import-system.md).', NULL),
        (4, 2, 1, 'Derivations to create statistical_unit for a complete picture of every EN,LU,ES for every atomic segment. (/search)', NULL, jsonb_build_array(
            '{"schema": "public", "name": "timepoints", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "timesegments", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "timeline_establishment", "suffix": ", `timeline_legal_unit`, `timeline_enterprise`, `timeline_power_group`", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "statistical_unit", "class": "derived"}'::jsonb
        )),
        (4, 2, 2, 'Derivations for UI listing of relevant time periods', NULL, jsonb_build_array(
            '{"schema": "public", "name": "timesegments_years", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "time_frame", "type": "VIEW"}'::jsonb
        )),
        (4, 2, 3, 'Derivations for drilling on facets of statistical_unit (/reports)', NULL, jsonb_build_array(
            '{"schema": "public", "name": "statistical_unit_facet", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "statistical_unit_facet_dirty_hash_slots", "class": "derived"}'::jsonb,
            '{"schema": "worker", "name": "statistical_unit_facet_state", "class": "infrastructure"}'::jsonb,
            '{"schema": "worker", "name": "statistical_unit_facet_slot_before", "class": "infrastructure"}'::jsonb
        )),
        (4, 2, 4, 'Derivations to create statistical_history for reporting and statistical_history_facet for drilldown.', 'A sparse delta table holds only changes: `statistical_history_facet_delta` per cell and month (units entering, leaving and moving, births, deaths, change counts and stats, each counted from the unit''s versions). `statistical_history` and `statistical_history_facet` are views summing it up to each period in `statistical_history_period`. Maintained per hash range before the unit flush, and added in by the reduce (STATBUS-558).', jsonb_build_array(
            '{"schema": "public", "name": "statistical_history_facet_delta", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "statistical_history_period", "class": "derived"}'::jsonb,
            '{"schema": "worker", "name": "statistical_history_facet_delta_state", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "statistical_history", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "statistical_history_facet", "type": "VIEW"}'::jsonb
        )),
        (4, 2, 5, 'Quality: checks that list units to look at (xz3jej, 05pe0x, h9mhxe)', 'Quality is the area of checks that list units to look at, as reports count them. Each check is a row of `quality_check` with an integer id: a rule of the enum `quality_rule` and, for a rule per summed variable, that variable; `switched_on` says whether it shows (1tx1ed) and `in_use()` whether it applies now (bxt67q). A row check (missing region, missing activity category, missing physical location, secondary activity equals primary) is decided by one statistical_unit row and is an element of its generated `quality_check_ids`. A relation check compares a legal unit with its establishments and has its own table, filled from its `_def` view by the reports phase''s step `worker.derive_quality` after statistical_unit is published. The dashboard counts every check with `quality_check_count()` and the search lists a check through `statistical_unit_quality()` or by its store.', jsonb_build_array(
            '{"schema": "public", "name": "quality_check", "class": "configuration"}'::jsonb,
            '{"schema": "public", "name": "quality_establishment_activity_differs", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "quality_legal_unit_establishment_stat", "class": "derived"}'::jsonb,
            '{"schema": "public", "name": "quality_establishment_activity_differs_def", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "quality_legal_unit_establishment_stat_def", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "legal_unit_establishment_stat_comparison", "type": "VIEW"}'::jsonb
        )),
        (4, 2, 6, 'Pipeline Weights', 'Configuration for pipeline step ordering and progress tracking.', jsonb_build_array(
            '{"schema": "worker", "name": "pipeline_step_weight", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "pipeline_step_weight", "type": "VIEW"}'::jsonb
        )),
        (5, 1, 1, 'Import System', 'Handles the ingestion of data from external files.', jsonb_build_array(
            '{"schema": "public", "name": "import_definition", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_step", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_definition_step", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_source_column", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_source_column_type", "type": "VIEW"}'::jsonb,
            '{"schema": "public", "name": "import_data_column", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_mapping", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_job", "class": "transient"}'::jsonb,
            '{"schema": "public", "name": "import_job_column", "class": "transient"}'::jsonb
        )),
        (6, 1, 1, 'Worker System', 'Handles background processing. A long-running worker process calls `worker.process_tasks()` to process tasks synchronously.', jsonb_build_array(
            '{"schema": "worker", "name": "tasks", "class": "infrastructure"}'::jsonb,
            '{"schema": "worker", "name": "command_registry", "class": "infrastructure"}'::jsonb,
            '{"schema": "worker", "name": "queue_registry", "class": "infrastructure"}'::jsonb,
            '{"schema": "worker", "name": "base_change_log", "class": "infrastructure"}'::jsonb,
            '{"schema": "worker", "name": "base_change_log_has_pending", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "worker_task", "type": "VIEW"}'::jsonb
        )),
        (7, 1, 1, 'Auth & System Tables/Views', NULL, jsonb_build_array(
            '{"schema": "auth", "name": "user", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "user", "type": "VIEW"}'::jsonb,
            '{"schema": "auth", "name": "api_key", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "api_key", "type": "VIEW"}'::jsonb,
            '{"schema": "auth", "name": "refresh_session", "class": "infrastructure"}'::jsonb,
            '{"schema": "auth", "name": "secrets", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "settings", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "region_access", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "activity_category_access", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "system_info", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "upgrade", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "upgrade_state_log", "class": "infrastructure"}'::jsonb,
            '{"schema": "public", "name": "upgrade_retention_caps", "class": "infrastructure"}'::jsonb,
            '{"schema": "db", "name": "migration", "class": "infrastructure"}'::jsonb,
            '{"schema": "db", "name": "extension_upgrade", "class": "infrastructure"}'::jsonb,
            '{"schema": "lifecycle_callbacks", "name": "registered_callback", "suffix": " and `supported_table`", "class": "infrastructure"}'::jsonb
        )),
        (8, 1, 1, 'Helper Views & Common Patterns', E'The schema includes numerous helper views, often for UI dropdowns or specific data access patterns. They follow consistent naming conventions:', NULL)
    ) AS t(group_order, level, ordering, title, description, entities) ORDER BY group_order, level, ordering;

BEGIN
    v_markdown := '# StatBus Data Model Summary

This document is automatically generated from the database schema by `test/sql/015_generate_data_model_doc.sql`. Do not edit it manually.

This document provides a compact overview of the StatBus database schema, focusing on entities, relationships, and key patterns.

## Table Classifications

Every table is classified by its trigger behavior, which determines how it must be handled during `public.reset()`:

| Class | Reset method | Why |
|-------|-------------|-----|
| **configuration** | `DELETE WHERE true` | Lifecycle callbacks regenerate import schema; TRUNCATE would bypass them |
| **base_data** | `TRUNCATE` | Worker change-tracking triggers are moot when all derived tables are also truncated |
| **link** | `TRUNCATE` | No worker triggers, no lifecycle callbacks |
| **classification** | `DELETE WHERE custom` | Cannot TRUNCATE selectively; only custom rows are removed |
| **reference** | `TRUNCATE` | System-provided lookups, no triggers with side effects |
| **derived** | `TRUNCATE` | Computed by worker pipeline, no delete-side triggers |
| **asset** | `TRUNCATE` | Only validation triggers, no delete-side effects |
| **transient** | Conditional `DELETE` | Import system tables, scoped by reset level |
| **infrastructure** | Never reset | Worker/auth/system tables |

Views have no class (they follow their underlying table).
';

    OPEN c_sections;
    LOOP
        FETCH c_sections INTO v_section_record;
        EXIT WHEN NOT FOUND;

        v_markdown := v_markdown || E'\n\n' || repeat('#', v_section_record.level + 1) || ' ' || v_section_record.title || E'\n';
        IF v_section_record.description IS NOT NULL THEN
            v_markdown := v_markdown || v_section_record.description || E'\n';
        END IF;

        IF v_section_record.title = 'Helper Views & Common Patterns' THEN
            v_markdown := v_markdown || E'\n';
            FOR v_pattern_data IN SELECT * FROM jsonb_array_elements(v_helper_patterns)
            LOOP
                v_markdown := v_markdown || format('- `*%s*`: %s' || E'\n', regexp_replace(v_pattern_data->>'pattern', '%', '', 'g'), v_pattern_data->>'description');
            END LOOP;
        END IF;

        IF v_section_record.title = 'Enum Definitions' THEN
            v_enum_markdown := E'\n';
            FOR v_enum_record IN
                SELECT
                    t.typname AS enum_name,
                    n.nspname AS enum_schema,
                    string_agg(format('`%s`', e.enumlabel), ', ' ORDER BY e.enumsortorder) AS enum_values
                FROM pg_type t
                JOIN pg_enum e ON t.oid = e.enumtypid
                JOIN pg_namespace n ON n.oid = t.typnamespace
                WHERE t.typtype = 'e' AND n.nspname IN ('public', 'worker', 'auth', 'db', 'lifecycle_callbacks')
                GROUP BY n.nspname, t.typname
                ORDER BY n.nspname, t.typname
            LOOP
                v_enum_markdown := v_enum_markdown || format(E'- **`%s.%s`**: %s\n', v_enum_record.enum_schema, v_enum_record.enum_name, v_enum_record.enum_values);
            END LOOP;
            v_markdown := v_markdown || v_enum_markdown;
        END IF;

        IF v_section_record.entities IS NULL THEN
            CONTINUE;
        END IF;

        FOR v_entity_data IN SELECT * FROM jsonb_array_elements(v_section_record.entities)
        LOOP
            v_documented_entities := v_documented_entities || jsonb_build_object(
                'schema', v_entity_data->>'schema',
                'name', v_entity_data->>'name'
            );
            IF v_entity_data->>'suffix' ILIKE '%`timeline_legal_unit`%' THEN
                v_documented_entities := v_documented_entities || '{"schema": "public", "name": "timeline_legal_unit"}'::jsonb;
                v_documented_entities := v_documented_entities || '{"schema": "public", "name": "timeline_enterprise"}'::jsonb;
                v_documented_entities := v_documented_entities || '{"schema": "public", "name": "timeline_power_group"}'::jsonb;
            END IF;
            IF v_entity_data->>'suffix' ILIKE '%`supported_table`%' THEN
                v_documented_entities := v_documented_entities || '{"schema": "lifecycle_callbacks", "name": "supported_table"}'::jsonb;
            END IF;

            v_entity_type = COALESCE(v_entity_data->>'type', 'BASE TABLE');

            -- Get all columns, prioritized for readability
            SELECT
                string_agg(column_name, ', ' ORDER BY priority, ordinal_position)
            INTO v_columns_str
            FROM (
                SELECT
                    column_name,
                    ordinal_position,
                    CASE
                        WHEN column_name = 'id' THEN 1
                        WHEN column_name ~ '(name|code|path|ident|slug|title|notes|command|value|label|sub|email|type)' THEN 2
                        WHEN column_name LIKE '%\_id' THEN 3
                        WHEN column_name LIKE 'valid\_%' OR column_name LIKE '%\_at' OR column_name LIKE '%\_on' THEN 4
                        WHEN column_name = 'enabled' THEN 5
                        ELSE 6
                    END as priority
                FROM information_schema.columns
                WHERE table_schema = v_entity_data->>'schema'
                  AND table_name = v_entity_data->>'name'
            ) sub;

            v_extras_str := '';
            IF v_entity_data ? 'short' THEN
                v_extras_str := v_extras_str || ' (' || (v_entity_data->>'short') || ')';
            END IF;

            SELECT EXISTS (
                SELECT 1 FROM information_schema.columns
                WHERE table_schema = v_entity_data->>'schema'
                  AND table_name = v_entity_data->>'name'
                  AND v_entity_data->>'name' <> 'time_frame'
                  AND (column_name IN ('valid_from', 'valid_after') OR table_name LIKE 'timeline_%')
            ) INTO v_is_temporal;

            IF v_is_temporal THEN
                v_extras_str := v_extras_str || ' (temporal)';
            END IF;

            IF v_entity_data ? 'class' THEN
                v_extras_str := v_extras_str || ' — **' || replace(v_entity_data->>'class', '_', ' ') || '**';
            END IF;

            v_markdown := v_markdown || format(E'\n- `%s(%s)`%s',
                v_entity_data->>'name' || COALESCE(v_entity_data->>'suffix',''),
                v_columns_str,
                v_extras_str
            );

            -- Get FKs for tables only
            IF v_entity_type = 'BASE TABLE' THEN
                SELECT string_agg(kcu.column_name, ', ' ORDER BY kcu.column_name)
                INTO v_fks_str
                FROM
                    information_schema.table_constraints AS tc
                    JOIN information_schema.key_column_usage AS kcu
                      ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
                WHERE tc.constraint_type = 'FOREIGN KEY'
                  AND tc.table_schema = v_entity_data->>'schema'
                  AND tc.table_name = v_entity_data->>'name';

                IF v_fks_str IS NOT NULL THEN
                    v_markdown := v_markdown || format(E'\n  - Key FKs: %s.', v_fks_str);
                END IF;
            END IF;

            WITH enums AS (
                SELECT t.typname, n.nspname
                FROM pg_type t
                JOIN pg_namespace n ON n.oid = t.typnamespace
                WHERE t.typtype = 'e'
            )
            SELECT string_agg(format('`%s` (`%s.%s`)', c.column_name, c.udt_schema, c.udt_name), ', ' ORDER BY c.column_name)
            INTO v_enums_str
            FROM information_schema.columns c
            JOIN enums ON c.udt_name = enums.typname AND c.udt_schema = enums.nspname
            WHERE c.table_schema = v_entity_data->>'schema'
              AND c.table_name = v_entity_data->>'name';

            IF v_enums_str IS NOT NULL THEN
                v_markdown := v_markdown || format(E'\n  - Enums: %s.', v_enums_str);
            END IF;
        END LOOP;
    END LOOP;
    CLOSE c_sections;

    v_markdown := v_markdown || E'\n\n## Naming Conventions (from `CONVENTIONS.md`)
- `x_id`: Foreign key to table `x`.
- `x_ident`: External identifier (not originating from this database).
- `x_at`: Timestamp with time zone (TIMESTAMPTZ).
- `x_on`: Date (DATE).
';

    -- Check for undocumented entities.
    -- information_schema.tables reports both BASE TABLE and VIEW rows, so
    -- filter to BASE TABLE only in the first branch — otherwise every view
    -- would appear twice (once as TABLE, once as VIEW) and show as
    -- undocumented with conflicting type labels.
    WITH all_entities AS (
        SELECT table_schema, table_name, 'TABLE' as type FROM information_schema.tables
        WHERE table_schema IN ('public', 'worker', 'auth', 'db', 'lifecycle_callbacks')
          AND table_type = 'BASE TABLE'
        UNION ALL
        SELECT table_schema, table_name, 'VIEW' as type FROM information_schema.views
        WHERE table_schema IN ('public', 'worker', 'auth', 'db', 'lifecycle_callbacks')
    ),
    documented AS (
        SELECT value->>'schema' as table_schema, value->>'name' as table_name
        FROM jsonb_array_elements(v_documented_entities)
    ),
    patterns AS (
        SELECT value->>'pattern' as pattern
        FROM jsonb_array_elements(v_helper_patterns)
    )
    SELECT string_agg(format('- `%s.%s` (%s)', table_schema, table_name, type), E'\n' ORDER BY table_schema, table_name)
    INTO v_undocumented_str
    FROM all_entities ae
    WHERE NOT EXISTS (
        SELECT 1 FROM documented d
        WHERE d.table_schema = ae.table_schema AND d.table_name = ae.table_name
    )
    AND NOT EXISTS (
        SELECT 1 FROM patterns p WHERE ae.table_name LIKE p.pattern
    )
    -- Exclude postgres extension tables
    AND ae.table_name NOT LIKE 'hypopg_%'
    AND ae.table_name NOT LIKE 'pg_stat_%';

    IF v_undocumented_str IS NOT NULL THEN
        undocumented := E'## Undocumented Entities\nThe following tables/views were found in the schema but are not yet documented. Please add them to a section or a helper pattern in `test/sql/015_generate_data_model_doc.sql`.\n\n' || v_undocumented_str;
    ELSE
        undocumented := 'OK: All entities documented or covered by a helper pattern.';
    END IF;

    markdown := v_markdown;
END;
$generate_data_model_summary$;

-- Generate the documentation and capture the output
SELECT * FROM public.generate_data_model_summary() \gset

-- Write to a results-side artifact (gitignored), never the tracked file.
\o test/results/015_data-model.md
SELECT :'markdown';
\o

-- Compare against the committed file; fail loudly on any disagreement.
-- Remedy on a genuine mismatch: review test/results/015_data-model.md, and
-- if it's correct, `cp` it over doc/data-model.md and commit.
DO $$
DECLARE
    v_generated text := pg_read_file('/statbus/test/results/015_data-model.md');
    v_committed text := pg_read_file('/statbus/doc/data-model.md');
BEGIN
    IF v_generated IS DISTINCT FROM v_committed THEN
        RAISE EXCEPTION E'STALE GENERATED FILE: doc/data-model.md\n  Live-schema generation disagrees with the committed file (generated % bytes, committed % bytes).\n  Fix: review test/results/015_data-model.md and, if correct, cp it over doc/data-model.md and commit.',
            length(v_generated), length(v_committed);
    END IF;
END $$;

-- Clean up the function
DROP FUNCTION public.generate_data_model_summary();

-- Turn decorative output back on for the test result
\t
\a

-- A simple select to confirm the script ran
SELECT 'Data model documentation generated in doc/data-model.md' AS result;

-- Output the undocumented list as the test result
SELECT :'undocumented';
