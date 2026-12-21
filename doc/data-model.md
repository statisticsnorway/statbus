# StatBus Data Model Summary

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


## Core Statistical Units (Hierarchy)
The system revolves around four main statistical units, often with temporal validity (`valid_from`, `valid_after`, `valid_to`):

- `establishment(id, name, sector_id, status_id, edit_by_user_id, unit_size_id, data_source_id, enterprise_id, legal_unit_id, image_id, valid_range, valid_from, valid_to, valid_until, edit_at, birth_date, death_date, free_econ_zone, edit_comment, primary_for_legal_unit, primary_for_enterprise)` (EST) (temporal) — **base data**
  - Key FKs: data_source_id, edit_by_user_id, enterprise_id, image_id, legal_unit_id, sector_id, status_id, unit_size_id, valid_range.
- `legal_unit(id, name, sector_id, status_id, legal_form_id, edit_by_user_id, unit_size_id, foreign_participation_id, data_source_id, enterprise_id, image_id, valid_range, valid_from, valid_to, valid_until, edit_at, birth_date, death_date, free_econ_zone, edit_comment, primary_for_enterprise)` (LU) (temporal) — **base data**
  - Key FKs: data_source_id, edit_by_user_id, enterprise_id, foreign_participation_id, image_id, legal_form_id, sector_id, status_id, unit_size_id.
- `enterprise(id, short_name, edit_by_user_id, edit_at, enabled, edit_comment)` (EN) — **base data**
  - Key FKs: edit_by_user_id.
- `power_group(id, ident, short_name, name, type_id, unit_size_id, data_source_id, foreign_participation_id, edit_by_user_id, edit_at, contact_person, edit_comment)` (PG) — **base data**
  - Key FKs: data_source_id, edit_by_user_id, foreign_participation_id, type_id, unit_size_id.

## Legal Unit Ownership & Control
Tables and views for tracking ownership/control relationships between legal units:

- `legal_relationship(id, type_id, reorg_type_id, derived_power_group_id, influencing_id, influenced_id, edit_by_user_id, valid_range, valid_from, valid_to, valid_until, edit_at, derived_influenced_power_level, primary_influencer_only, percentage, edit_comment)` (temporal) — **base data**
  - Key FKs: derived_power_group_id, edit_by_user_id, influenced_id, influencing_id, primary_influencer_only, reorg_type_id, type_id, type_id, valid_range, valid_range.
- `power_root(id, power_group_id, derived_root_legal_unit_id, custom_root_legal_unit_id, root_legal_unit_id, edit_by_user_id, valid_range, valid_from, valid_to, valid_until, edit_at, derived_root_status, edit_comment)` (temporal) — **base data**
  - Key FKs: custom_root_legal_unit_id, derived_root_legal_unit_id, edit_by_user_id, power_group_id, valid_range, valid_range.
  - Enums: `derived_root_status` (`public.power_group_root_status`).
- `power_group_def(power_group_id, depth, width, reach)`
- `legal_relationship_cluster(legal_relationship_id, power_group_id)`
- `power_group_active(id, ident, short_name, name, type_id)`
- `power_group_membership(power_group_ident, power_group_id, legal_unit_id, valid_range, power_level)`

## Common Links for Core Units (PG, EN, LU, EST)
These tables link to any of the four core statistical units:

- `external_ident(id, type_id, ident, idents, labels, establishment_id, legal_unit_id, enterprise_id, power_group_id, edit_by_user_id, person_id, edit_at, shape, edit_comment)` — **base data**
  - Key FKs: edit_by_user_id, enterprise_id, person_id, power_group_id, type_id.
  - Enums: `shape` (`public.external_ident_shape`).
- `image(id, type, uploaded_by_user_id, uploaded_at, data)` — **asset**
  - Key FKs: uploaded_by_user_id.
- `tag_for_unit(id, tag_id, establishment_id, legal_unit_id, enterprise_id, power_group_id, edit_by_user_id, created_at, edit_at, edit_comment)` — **link**
  - Key FKs: edit_by_user_id, enterprise_id, power_group_id, tag_id.
- `unit_notes(id, notes, establishment_id, legal_unit_id, enterprise_id, power_group_id, edit_by_user_id, created_at, edit_at, edit_comment)` — **link**
  - Key FKs: edit_by_user_id, enterprise_id, power_group_id.
- `enterprise_external_idents(unit_type, external_idents, unit_id, valid_from, valid_to, valid_until)` (temporal)
  - Enums: `unit_type` (`public.statistical_unit_type`).

## Key Supporting Entities & Classifications


### Activity

- `activity(id, type, category_id, data_source_id, edit_by_user_id, establishment_id, legal_unit_id, valid_range, valid_from, valid_to, valid_until, edit_at, edit_comment)` (temporal) — **base data**
  - Key FKs: category_id, data_source_id, edit_by_user_id, establishment_id, legal_unit_id, valid_range, valid_range.
  - Enums: `type` (`public.activity_type`).
- `activity_category(id, path, label, code, name, standard_id, parent_id, created_at, updated_at, enabled, level, description, custom)` — **classification**
  - Key FKs: parent_id, standard_id.
- `activity_category_standard(id, code, name, code_pattern, enabled, description, lasts_to)` — **reference**
  - Enums: `code_pattern` (`public.activity_category_code_behaviour`).
- `activity_category_isic_v4(path, label, code, name, standard, description)`
- `activity_category_nace_v2_1(path, label, code, name, standard, description)`

### Location & Contact

- `location(id, type, postcode, region_id, country_id, establishment_id, legal_unit_id, data_source_id, edit_by_user_id, region_version_id, valid_range, valid_from, valid_to, valid_until, edit_at, address_part1, address_part2, address_part3, postplace, latitude, longitude, altitude, edit_comment)` (temporal) — **base data**
  - Key FKs: country_id, data_source_id, edit_by_user_id, establishment_id, legal_unit_id, region_id, region_id, region_version_id, region_version_id, valid_range, valid_range.
  - Enums: `type` (`public.location_type`).
- `contact(id, email_address, establishment_id, legal_unit_id, data_source_id, edit_by_user_id, valid_range, valid_from, valid_to, valid_until, edit_at, web_address, phone_number, landline, mobile_number, fax_number, edit_comment)` (temporal) — **base data**
  - Key FKs: data_source_id, edit_by_user_id, establishment_id, legal_unit_id, valid_range, valid_range.
- `region(id, path, label, code, name, parent_id, version_id, level, latitude, longitude, altitude, kind)` — **reference**
  - Key FKs: parent_id, version_id.
  - Enums: `kind` (`public.region_kind`).
- `region_version(id, code, name, created_at, updated_at, enabled, description, lasts_to, custom)` — **reference**
- `country(id, name, created_at, updated_at, enabled, iso_2, iso_3, iso_num, custom, latitude, longitude)` — **reference**
- `country_view(id, name, enabled, iso_2, iso_3, iso_num, custom)`

### Persons

- `person(id, given_name, middle_name, family_name, country_id, edit_by_user_id, created_at, edit_at, birth_date, sex, phone_number, mobile_number, address_part1, address_part2, address_part3, death_date, edit_comment)` — **link**
  - Key FKs: country_id, edit_by_user_id.
  - Enums: `sex` (`public.person_sex`).
- `person_for_unit(id, person_id, person_role_id, data_source_id, establishment_id, legal_unit_id, edit_by_user_id, valid_range, valid_from, valid_to, valid_until, edit_at, edit_comment)` (temporal) — **link**
  - Key FKs: data_source_id, edit_by_user_id, establishment_id, legal_unit_id, person_id, person_role_id, valid_range, valid_range.
- `person_role(id, code, name, created_at, updated_at, enabled, custom)` — **reference**

### Statistics

- `stat_for_unit(id, value_int, value_float, value_string, value_bool, stat_definition_id, data_source_id, establishment_id, legal_unit_id, edit_by_user_id, valid_range, valid_from, valid_to, valid_until, edit_at, edit_comment, stat)` (temporal) — **base data**
  - Key FKs: data_source_id, edit_by_user_id, establishment_id, legal_unit_id, stat_definition_id, valid_range, valid_range.
- `stat_definition(id, code, type, name, enabled, frequency, description, priority, lu_es_rollup)` — **configuration**
  - Enums: `frequency` (`public.stat_frequency`), `lu_es_rollup` (`public.lu_es_rollup`), `type` (`public.stat_type`).

### General Code/Classification Tables
These tables typically store codes, names, and flags for `custom` and `enabled` status.

- `data_source(id, code, name, created_at, updated_at, enabled, custom)` — **classification**
- `power_group_type(id, code, name, created_at, updated_at, enabled, custom)` — **classification**
- `external_ident_type(id, code, name, labels, value_expression, enabled, shape, description, priority, rule_message, rule_since, check_function)` — **configuration**
  - Enums: `shape` (`public.external_ident_shape`).
- `external_ident_exemption(id, type_id, ident, edit_by_user_id, edit_at, reason)` — **configuration**
  - Key FKs: edit_by_user_id, type_id.
- `ident_check_function(name, description)`
- `foreign_participation(id, code, name, created_at, updated_at, enabled, custom)` — **classification**
- `legal_form(id, code, name, created_at, updated_at, enabled, custom)` — **classification**
- `legal_reorg_type(id, code, name, created_at, updated_at, enabled, description, custom)` — **classification**
- `legal_rel_type(id, code, name, created_at, updated_at, enabled, description, primary_influencer_only, custom)` — **classification**
- `sector(id, path, label, code, name, parent_id, created_at, updated_at, enabled, description, custom)` — **classification**
- `status(id, code, name, created_at, updated_at, enabled, assigned_by_default, used_for_counting, priority, custom)` — **classification**
- `tag(id, path, label, code, name, parent_id, context_valid_on, created_at, updated_at, enabled, level, description, context_valid_from, context_valid_to, context_valid_until, custom)` — **classification**
  - Key FKs: parent_id.
- `unit_size(id, code, name, created_at, updated_at, enabled, custom)` — **classification**

### Enum Definitions
Enumerated types used across the schema, with their possible values.

- **`auth.login_error_code`**: `USER_NOT_FOUND`, `USER_NOT_CONFIRMED_EMAIL`, `USER_DELETED`, `USER_MISSING_PASSWORD`, `WRONG_PASSWORD`, `REFRESH_NO_TOKEN_COOKIE`, `REFRESH_INVALID_TOKEN_TYPE`, `REFRESH_USER_NOT_FOUND_OR_DELETED`, `REFRESH_SESSION_INVALID_OR_SUPERSEDED`
- **`public.activity_category_code_behaviour`**: `digits`, `dot_after_two_digits`
- **`public.activity_type`**: `primary`, `secondary`, `ancilliary`
- **`public.docker_images_status_type`**: `building`, `ready`, `failed`
- **`public.external_ident_shape`**: `regular`, `hierarchical`
- **`public.hierarchy_scope`**: `all`, `tree`, `details`
- **`public.history_resolution`**: `year`, `year-month`
- **`public.import_data_column_purpose`**: `source_input`, `internal`, `pk_id`, `metadata`, `ignored`
- **`public.import_data_state`**: `pending`, `analysing`, `analysed`, `processing`, `processed`, `error`
- **`public.import_date_format`**: `YYYY-MM-DD`, `DD.MM.YYYY`, `DD/MM/YYYY`, `MM/DD/YYYY`
- **`public.import_empty_cells`**: `patch`, `upsert`
- **`public.import_file_requires`**: `nothing`, `one_of_step`, `one_of_step_when_inserting`
- **`public.import_job_approved_rows`**: `ok`, `ok_and_warning`
- **`public.import_job_column_use`**: `used`, `ignored`, `unknown`, `filled_by_job`
- **`public.import_job_state`**: `waiting_for_upload`, `upload_completed`, `preparing_data`, `analysing_data`, `waiting_for_review`, `approved`, `rejected`, `processing_data`, `failed`, `finished`, `stopped`
- **`public.import_mode`**: `legal_unit`, `establishment_formal`, `establishment_informal`, `generic_unit`, `legal_relationship`, `identifier_correction`
- **`public.import_review_mode`**: `if_warnings_or_errors`, `if_errors`, `always`, `never`
- **`public.import_row_action_type`**: `use`, `skip`, `hold`
- **`public.import_row_operation_type`**: `insert`, `update`
- **`public.import_source_expression`**: `now`, `default`
- **`public.import_step_phase`**: `analyse`, `process`
- **`public.import_step_runs`**: `always`, `when_file_has_its_columns`
- **`public.import_strategy`**: `insert_only`, `update_only`, `insert_or_update`
- **`public.import_valid_time_from`**: `job_provided`, `source_columns`
- **`public.location_type`**: `physical`, `postal`
- **`public.lu_es_rollup`**: `sum`, `max`
- **`public.person_sex`**: `Male`, `Female`
- **`public.power_group_root_status`**: `single`, `cycle`, `multi`
- **`public.quality_check_kind`**: `row`, `relation`
- **`public.quality_rule`**: `missing_region`, `missing_activity_category`, `missing_physical_location`, `establishment_activity_differs`, `establishments_above_legal_unit`, `legal_unit_above_establishments`, `secondary_activity_equals_primary`
- **`public.region_kind`**: `regular`, `auxiliary`, `missing`
- **`public.release_builds_status_type`**: `building`, `ready`, `failed`
- **`public.release_status_type`**: `commit`, `prerelease`, `release`
- **`public.reset_scope`**: `units`, `getting-started`, `customisation`
- **`public.stat_frequency`**: `daily`, `weekly`, `biweekly`, `monthly`, `bimonthly`, `quarterly`, `semesterly`, `yearly`
- **`public.stat_type`**: `int`, `float`, `string`, `bool`
- **`public.statbus_role`**: `admin_user`, `regular_user`, `restricted_user`, `external_user`
- **`public.statistical_unit_type`**: `establishment`, `legal_unit`, `enterprise`, `power_group`
- **`public.time_frame_kind`**: `live`, `relative`, `fixed`
- **`public.upgrade_actor_source`**: `verified`, `self-reported`, `absent`
- **`public.upgrade_failure_code`**: `MIGRATION_FAILED`, `BACKUP_FAILED`, `DOCKER_UP_FAILED`, `HEALTHCHECK_REST_DOWN`, `HEALTHCHECK_APP_DOWN`, `HEALTHCHECK_DB_DOWN`, `ROLLBACK_FAILED_GIT_CORRUPT`, `ROLLBACK_FAILED_DB_RESTORE`, `UPGRADE_STOPPED_NOTHING_CHANGED`, `ROLLBACK_FAILED_SERVICES_UP`, `ROLLBACK_FAILED_SERVICES_NOT_STOPPED`, `ROLLBACK_FAILED_BINARY_CORRUPT`, `BINARY_REPLACE_FAILED`, `BINARY_BUILD_FAILED`, `INSTALL_FIXUP_FAILED`, `GIT_FETCH_FAILED_RETRYABLE`, `INSTALL_PRECONDITION_FAILED`, `ROLLBACK_SCHEMA_FLOOR_FAILED`
- **`public.upgrade_state`**: `available`, `scheduled`, `in_progress`, `completed`, `failed`, `rolled_back`, `dismissed`, `skipped`, `superseded`
- **`worker.child_mode`**: `concurrent`, `serial`
- **`worker.process_mode`**: `serial`, `concurrent`
- **`worker.task_state`**: `pending`, `processing`, `interrupted`, `waiting`, `completed`, `failed`


## Temporal Data & History
**Unit existence and record validity.** A unit exists at an instant d iff `COALESCE(birth_date, valid_from) <= d AND (death_date IS NULL OR death_date > d) AND valid_until > d` for the record covering d (STATBUS-460). It is implemented once, as `public.unit_existence_from(valid_from, birth_date)` = `GREATEST(valid_from, birth_date)` and `public.unit_existence_until(valid_until, death_date)` = `LEAST(valid_until, death_date)`: a unit exists at d iff `unit_existence_from <= d < unit_existence_until`, and the temporal primary key guarantees at most one such record per unit. PostgREST exposes it as the computed fields `existence_from` and `existence_until` on `statistical_unit`, `legal_unit` and `establishment` (filter `existence_from=lte.d&existence_until=gt.d`, app helper `app/src/lib/unit-existence.ts`). Every screen that answers "which units exist at d" uses it: the Units-over-time chart (`statistical_history`, `statistical_history_facet`, from the deltas of `statistical_history_facet_stock_delta`), the dashboard unit cards (which add `used_for_counting`, giving exactly the chart's `countable_count`), the Units Missing Region and Units Missing Activity Category cards, the Statistical Units list and its export, and the unit detail pages (`legal_unit_hierarchy`, `establishment_hierarchy`, `statistical_unit_enterprise_id`, `statistical_unit_stats`, `relevant_statistical_units`). A record covering d is not the same as the unit existing at d: a record may be wider than the unit's life. The Reports drilldown follows the same rule: `statistical_unit_facet` is aggregated by each record's existence window rather than its record window (STATBUS-475). The import side keeps data consistent with that rule: a unit's life must overlap the validity period of every record that claims it, so the `date_consistency` import step rejects a row iff `birth_date >= valid_until` or `death_date <= valid_from`. This is overlap, not containment: a birth or death inside the record's period is legal (STATBUS-461, see doc/import-system.md).


### Derivations to create statistical_unit for a complete picture of every EN,LU,ES for every atomic segment. (/search)

- `timepoints(unit_type, unit_id, timepoint)` — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `timesegments(unit_type, unit_id, valid_from, valid_until)` (temporal) — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `timeline_establishment, `timeline_legal_unit`, `timeline_enterprise`, `timeline_power_group`(unit_type, name, primary_activity_category_path, primary_activity_category_code, secondary_activity_category_path, secondary_activity_category_code, activity_category_paths, sector_path, sector_code, sector_name, data_source_codes, legal_form_code, legal_form_name, physical_postcode, physical_region_path, physical_region_code, postal_postcode, postal_region_path, postal_region_code, email_address, unit_size_code, status_code, unit_id, primary_activity_category_id, secondary_activity_category_id, sector_id, legal_form_id, physical_region_id, physical_country_id, postal_region_id, postal_country_id, unit_size_id, status_id, last_edit_by_user_id, establishment_id, legal_unit_id, enterprise_id, valid_from, valid_to, valid_until, last_edit_at, birth_date, death_date, search, data_source_ids, physical_address_part1, physical_address_part2, physical_address_part3, physical_postplace, physical_country_iso_2, latitude, longitude, altitude, domestic, postal_address_part1, postal_address_part2, postal_address_part3, postal_postplace, postal_country_iso_2, web_address, phone_number, landline, mobile_number, fax_number, used_for_counting, last_edit_comment, has_legal_unit, primary_for_enterprise, primary_for_legal_unit, stats, stats_summary, related_establishment_ids, excluded_establishment_ids, included_establishment_ids, related_legal_unit_ids, excluded_legal_unit_ids, included_legal_unit_ids, related_enterprise_ids, excluded_enterprise_ids, included_enterprise_ids)` (temporal) — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `statistical_unit(unit_type, external_idents, name, primary_activity_category_path, primary_activity_category_code, secondary_activity_category_path, secondary_activity_category_code, activity_category_paths, sector_path, sector_code, sector_name, data_source_codes, legal_form_code, legal_form_name, physical_postcode, physical_region_path, physical_region_code, postal_postcode, postal_region_path, postal_region_code, email_address, unit_size_code, status_code, tag_paths, unit_id, primary_activity_category_id, secondary_activity_category_id, sector_id, legal_form_id, physical_region_id, physical_country_id, postal_region_id, postal_country_id, unit_size_id, status_id, last_edit_by_user_id, valid_from, valid_to, valid_until, last_edit_at, valid_range, birth_date, death_date, search, data_source_ids, physical_address_part1, physical_address_part2, physical_address_part3, physical_postplace, physical_country_iso_2, latitude, longitude, altitude, domestic, postal_address_part1, postal_address_part2, postal_address_part3, postal_postplace, postal_country_iso_2, web_address, phone_number, landline, mobile_number, fax_number, used_for_counting, last_edit_comment, has_legal_unit, related_establishment_ids, excluded_establishment_ids, included_establishment_ids, related_legal_unit_ids, excluded_legal_unit_ids, included_legal_unit_ids, related_enterprise_ids, excluded_enterprise_ids, included_enterprise_ids, stats, stats_summary, included_establishment_count, included_legal_unit_count, included_enterprise_count, hash_slot, quality_check_ids)` (temporal) — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).

### Derivations for UI listing of relevant time periods

- `timesegments_years(year)` — **derived**
- `time_frame(ident, name, equals_frame_ident, valid_from, valid_to, valid_on, kind, year, group, group_explanation)`
  - Enums: `kind` (`public.time_frame_kind`).

### Derivations for drilling on facets of statistical_unit (/reports)

- `statistical_unit_facet(unit_type, physical_region_path, primary_activity_category_path, sector_path, legal_form_id, physical_country_id, status_id, valid_from, valid_to, valid_until, count, stats_summary)` (temporal) — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `statistical_unit_facet_dirty_hash_slots(dirty_hash_slot)` — **derived**
- `statistical_unit_facet_state(recount_all, recount_slots)` — **infrastructure**
- `statistical_unit_facet_slot_before(unit_type, physical_region_path, primary_activity_category_path, sector_path, legal_form_id, physical_country_id, status_id, valid_from, valid_to, valid_until, hash_slot, count, stats_summary)` (temporal) — **infrastructure**
  - Enums: `unit_type` (`public.statistical_unit_type`).

### Derivations to create statistical_history for reporting and statistical_history_facet for drilldown.
A sparse delta table holds only changes: `statistical_history_facet_delta` per cell and month (units entering, leaving and moving, births, deaths, change counts and stats, each counted from the unit's versions). `statistical_history` and `statistical_history_facet` are views summing it up to each period in `statistical_history_period`. Maintained per hash range before the unit flush, and added in by the reduce (STATBUS-558).

- `statistical_history_facet_delta(unit_type, primary_activity_category_path, secondary_activity_category_path, sector_path, physical_region_path, name_change_count, legal_form_id, physical_country_id, unit_size_id, status_id, on_month, exists_added_count, exists_removed_count, countable_added_count, countable_removed_count, exists_moved_in_count, exists_moved_out_count, countable_moved_in_count, countable_moved_out_count, births, deaths, primary_activity_category_change_count, secondary_activity_category_change_count, sector_change_count, legal_form_change_count, physical_region_change_count, physical_country_change_count, physical_address_change_count, unit_size_change_count, status_change_count, stats_delta, stats_ended_month, stats_ended_year, unit_ids)` — **derived**
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `statistical_history_period(resolution, year, month, prev_stop, curr_start, curr_stop)` — **derived**
  - Enums: `resolution` (`public.history_resolution`).
- `statistical_history_facet_delta_state(flushed_generation, rebuild_generation, rebuild_needed)` — **infrastructure**
- `statistical_history(unit_type, name_change_count, resolution, year, month, exists_count, exists_change, exists_added_count, exists_removed_count, countable_count, countable_change, countable_added_count, countable_removed_count, births, deaths, primary_activity_category_change_count, secondary_activity_category_change_count, sector_change_count, legal_form_change_count, physical_region_change_count, physical_country_change_count, physical_address_change_count, stats_summary, hash_partition, exists_moved_in_count, exists_moved_out_count, countable_moved_in_count, countable_moved_out_count)`
  - Enums: `resolution` (`public.history_resolution`), `unit_type` (`public.statistical_unit_type`).
- `statistical_history_facet(unit_type, primary_activity_category_path, secondary_activity_category_path, sector_path, physical_region_path, name_change_count, legal_form_id, physical_country_id, unit_size_id, status_id, resolution, year, month, exists_count, exists_change, exists_added_count, exists_removed_count, countable_count, countable_change, countable_added_count, countable_removed_count, births, deaths, primary_activity_category_change_count, secondary_activity_category_change_count, sector_change_count, legal_form_change_count, physical_region_change_count, physical_country_change_count, physical_address_change_count, unit_size_change_count, status_change_count, stats_summary, exists_moved_in_count, exists_moved_out_count, countable_moved_in_count, countable_moved_out_count)`
  - Enums: `resolution` (`public.history_resolution`), `unit_type` (`public.statistical_unit_type`).

### Quality: checks that list units to look at (xz3jej, 05pe0x, h9mhxe)
Quality is the area of checks that list units to look at, as reports count them. Each check is a row of `quality_check` with an integer id: a rule of the enum `quality_rule` and, for a rule per summed variable, that variable; `switched_on` says whether it shows (1tx1ed) and `in_use()` whether it applies now (bxt67q). A row check (missing region, missing activity category, missing physical location, secondary activity equals primary) is decided by one statistical_unit row and is an element of its generated `quality_check_ids`. A relation check compares a legal unit with its establishments and has its own table, filled from its `_def` view by the reports phase's step `worker.derive_quality` after statistical_unit is published. The dashboard counts every check with `quality_check_count()` and the search lists a check through `statistical_unit_quality()` or by its store.

- `quality_check(id, stat_definition_id, switched_on, rule, kind, priority)` — **configuration**
  - Key FKs: stat_definition_id.
  - Enums: `kind` (`public.quality_check_kind`), `rule` (`public.quality_rule`).
- `quality_establishment_activity_differs(unit_type, check_id, unit_id, primary_establishment_id, legal_unit_activity_category_id, establishment_activity_category_id, valid_range, existence_from, existence_until, hash_slot)` — **derived**
  - Key FKs: check_id, establishment_activity_category_id, legal_unit_activity_category_id, primary_establishment_id, unit_id, unit_type, valid_range, valid_range.
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `quality_legal_unit_establishment_stat(unit_type, legal_unit_value, check_id, unit_id, stat_definition_id, valid_range, existence_from, existence_until, hash_slot, establishments_sum, establishment_count)` — **derived**
  - Key FKs: check_id, stat_definition_id, stat_definition_id, unit_id, unit_type, valid_range.
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `quality_establishment_activity_differs_def(unit_type, check_id, unit_id, primary_establishment_id, legal_unit_activity_category_id, establishment_activity_category_id, valid_range, existence_from, existence_until, hash_slot)`
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `quality_legal_unit_establishment_stat_def(unit_type, legal_unit_value, check_id, unit_id, stat_definition_id, valid_range, existence_from, existence_until, hash_slot, establishments_sum, establishment_count)`
  - Enums: `unit_type` (`public.statistical_unit_type`).
- `legal_unit_establishment_stat_comparison(unit_type, stat_code, legal_unit_value, establishments_with_value, unit_id, valid_from, valid_until, establishment_count, establishments_sum, hash_slot)` (temporal)
  - Enums: `unit_type` (`public.statistical_unit_type`).

### Pipeline Weights
Configuration for pipeline step ordering and progress tracking.

- `pipeline_step_weight(step, weight, seq, phase)` — **infrastructure**
  - Key FKs: step.
- `pipeline_step_weight(phase, step, weight, seq)`

## Import System
Handles the ingestion of data from external files.

- `import_definition(id, slug, name, data_source_id, user_id, valid_time_from, created_at, updated_at, enabled, note, strategy, mode, custom, valid, validation_error, default_retention_period, import_as_null, unique_units, empty_cells, date_format)` — **transient**
  - Key FKs: data_source_id, user_id.
  - Enums: `date_format` (`public.import_date_format`), `empty_cells` (`public.import_empty_cells`), `mode` (`public.import_mode`), `strategy` (`public.import_strategy`), `valid_time_from` (`public.import_valid_time_from`).
- `import_step(id, code, name, created_at, updated_at, priority, analyse_procedure, process_procedure, is_holistic, runs, runs_reason)` — **transient**
  - Enums: `runs` (`public.import_step_runs`).
- `import_definition_step(definition_id, step_id)` — **transient**
  - Key FKs: definition_id, step_id.
- `import_source_column(id, column_name, definition_id, created_at, updated_at, priority)` — **transient**
  - Key FKs: definition_id.
- `import_source_column_type(column_name, target_pg_type, definition_id, priority)`
- `import_data_column(id, column_name, column_type, default_value, is_uniquely_identifying, target_pg_type, step_id, created_at, updated_at, priority, purpose, is_nullable, file_requires)` — **transient**
  - Key FKs: step_id.
  - Enums: `file_requires` (`public.import_file_requires`), `purpose` (`public.import_data_column_purpose`).
- `import_mapping(id, source_value, definition_id, source_column_id, target_data_column_id, created_at, updated_at, source_expression, is_ignored, target_data_column_purpose)` — **transient**
  - Key FKs: definition_id, source_column_id, target_data_column_id, target_data_column_id, target_data_column_purpose.
  - Enums: `source_expression` (`public.import_source_expression`), `target_data_column_purpose` (`public.import_data_column_purpose`).
- `import_job(id, slug, time_frame_ident, default_data_source_code, upload_table_name, data_table_name, current_step_code, definition_id, user_id, approved_by_user_id, stopped_by_user_id, rejected_by_user_id, derived_from_job_id, created_at, updated_at, preparing_data_at, analysis_start_at, analysis_stop_at, changes_approved_at, changes_rejected_at, processing_start_at, processing_stop_at, expires_at, stopped_at, description, note, default_valid_from, default_valid_to, priority, analysis_batch_size, processing_batch_size, definition_snapshot, analysis_completed_pct, analysis_rows_per_sec, current_step_priority, max_analysis_priority, total_analysis_steps_weighted, completed_analysis_steps_weighted, total_rows, imported_rows, import_completed_pct, import_rows_per_sec, last_progress_update, state, error, review, edit_comment, error_count, warning_count, unique_units, truncate_overlong, warning, empty_cells, empty_cells_cleared_count, strategy, approved_rows, held_back_warning_row_count, date_format)` — **transient**
  - Key FKs: approved_by_user_id, definition_id, derived_from_job_id, rejected_by_user_id, stopped_by_user_id, user_id.
  - Enums: `approved_rows` (`public.import_job_approved_rows`), `date_format` (`public.import_date_format`), `empty_cells` (`public.import_empty_cells`), `review` (`public.import_review_mode`), `state` (`public.import_job_state`), `strategy` (`public.import_strategy`).
- `import_job_column(column_name, job_id, ordinal, use, data_column, reason)` — **transient**
  - Key FKs: job_id.
  - Enums: `use` (`public.import_job_column_use`).

## Worker System
Handles background processing. A long-running worker process calls `worker.process_tasks()` to process tasks synchronously.

- `tasks(id, command, parent_id, created_at, process_start_at, completed_at, scheduled_at, process_stop_at, priority, state, process_duration_ms, error, worker_pid, payload, child_mode, depth, completion_duration_ms, info)` — **infrastructure**
  - Key FKs: command, command, parent_id.
  - Enums: `child_mode` (`worker.child_mode`), `state` (`worker.task_state`).
- `command_registry(command, created_at, handler_procedure, before_procedure, after_procedure, description, queue, schedule_interval)` — **infrastructure**
  - Key FKs: queue.
- `queue_registry(queue, description, default_concurrency)` — **infrastructure**
- `base_change_log(valid_ranges, establishment_ids, legal_unit_ids, enterprise_ids, power_group_ids)` — **infrastructure**
- `base_change_log_has_pending(has_pending)` — **infrastructure**
- `worker_task(id, command, command_description, parent_id, created_at, process_start_at, process_stop_at, completed_at, scheduled_at, priority, state, depth, child_mode, process_duration_ms, completion_duration_ms, error, worker_pid, payload, info, queue)`
  - Enums: `child_mode` (`worker.child_mode`), `state` (`worker.task_state`).

## Auth & System Tables/Views

- `user(id, sub, display_name, email, email_confirmed_at, created_at, updated_at, last_sign_in_at, deleted_at, password, encrypted_password, statbus_role)` — **infrastructure**
  - Enums: `statbus_role` (`public.statbus_role`).
- `user(id, sub, display_name, email, email_confirmed_at, created_at, updated_at, last_sign_in_at, deleted_at, password, statbus_role)`
  - Enums: `statbus_role` (`public.statbus_role`).
- `api_key(id, user_id, created_at, expires_at, revoked_at, jti, description, token)` — **infrastructure**
  - Key FKs: user_id.
- `api_key(id, user_id, created_at, expires_at, revoked_at, jti, description, token)`
- `refresh_session(id, user_id, created_at, last_used_at, expires_at, jti, refresh_version, user_agent, ip_address)` — **infrastructure**
  - Key FKs: user_id.
- `secrets(value, created_at, updated_at, key, description)` — **infrastructure**
- `settings(id, activity_category_standard_id, country_id, region_version_id, only_one_setting, required_to_be_enabled, partition_count_target)` — **infrastructure**
  - Key FKs: activity_category_standard_id, activity_category_standard_id, country_id, region_version_id, region_version_id, required_to_be_enabled, required_to_be_enabled.
- `region_access(id, user_id, region_id)` — **infrastructure**
  - Key FKs: region_id, user_id.
- `activity_category_access(id, user_id, activity_category_id)` — **infrastructure**
  - Key FKs: activity_category_id, user_id.
- `system_info(value, updated_at, key)` — **infrastructure**
- `upgrade(id, backup_path, log_relative_file_path, failure_code, committed_at, discovered_at, scheduled_at, started_at, completed_at, rolled_back_at, skipped_at, superseded_at, dismissed_at, recovery_parked_at, rollback_finish_pending_at, commit_sha, commit_tags, release_status, summary, changes, has_migrations, error, from_commit_version, docker_images_downloaded, state, commit_version, docker_images_status, release_builds_status, recreate, recovery_attempts, recovery_parked_reason, tree_convergence_required, claim_token)` — **infrastructure**
  - Enums: `docker_images_status` (`public.docker_images_status_type`), `failure_code` (`public.upgrade_failure_code`), `release_builds_status` (`public.release_builds_status_type`), `release_status` (`public.release_status_type`), `state` (`public.upgrade_state`).
- `upgrade_state_log(id, application_name, old_log_relative_file_path, old_backup_path, upgrade_id, old_parked_at, new_parked_at, logged_at, old_rollback_finish_pending_at, new_rollback_finish_pending_at, old_state, new_state, query, backend_pid, actor, actor_source, old_error, old_recovery_parked_reason, old_recovery_attempts)` — **infrastructure**
  - Enums: `actor_source` (`public.upgrade_actor_source`), `new_state` (`public.upgrade_state`), `old_state` (`public.upgrade_state`).
- `upgrade_retention_caps(release_status, state, time_cap, count_cap, install_purge)` — **infrastructure**
  - Enums: `release_status` (`public.release_status_type`), `state` (`public.upgrade_state`).
- `migration(id, filename, applied_at, version, description, duration_ms, content_hash)` — **infrastructure**
- `extension_upgrade(id, applied_at, extension, from_version, to_version)` — **infrastructure**
- `registered_callback and `supported_table`(label, table_names, priority, generate_procedure, cleanup_procedure)` — **infrastructure**

## Helper Views & Common Patterns
The schema includes numerous helper views, often for UI dropdowns or specific data access patterns. They follow consistent naming conventions:

- `*_upload*`: Stores raw data from user file uploads for an import job. Transient.
- `*_data*`: Intermediate data table for an import job, holding source data and analysis results. Transient.
- `*_def*`: The definition of a view, often used as a building block for other views.
- `*_used*`: Views showing distinct classification values currently in use.
- `*_used_row*`: The classification rows statistical units use, as ids the worker derives; the matching `_used` view reads their current names.
- `*_enabled*`: Views listing all enabled classification codes (system-defined + custom).
- `*_custom*`: Writable views for inserting new custom classification codes.
- `*_system*`: Writable views for inserting new system-defined classification codes (typically used during initial setup).
- `*_ordered*`: Views providing a specific sort order for classifications, often for UI display.
- `*_active*`: Views that filter for currently active (temporal) records, e.g. `power_group_active`.
- `*__for_portion_of_valid*`: Helper view created by sql_saga for temporal REST updates (FOR PORTION OF).
- `*_custom_only*`: Helper view for listing and loading custom classification data, separating it from system-provided data.
- `*_staging*`: Internal staging table for bulk inserts, merged into main table at end of batch processing.
- `*_factory_default*`: The table's rows as shipped with StatBus, keyed by code; `public.reset()` restores the system rows to them (activity category standards, sectors and legal forms at scope `getting-started`, the /admin customisations at `customisation`). Reset never changes these tables.


## Naming Conventions (from `CONVENTIONS.md`)
- `x_id`: Foreign key to table `x`.
- `x_ident`: External identifier (not originating from this database).
- `x_at`: Timestamp with time zone (TIMESTAMPTZ).
- `x_on`: Date (DATE).

