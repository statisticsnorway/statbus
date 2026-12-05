# Statbus Import System (`import_job`)

## Introduction

The Statbus import system provides a flexible and robust way to load external data into the statistical unit register. It replaces the older, view-based import mechanism with a declarative, multi-stage, batch-oriented process managed through the `import_job` table and associated metadata.

This system allows defining complex import processes that can affect multiple related tables (like legal units, establishments, locations, activities, contacts, etc.) within a single, manageable import job.

## BRREG operator validity

Both `samples/norway/brreg/brreg-import-selection.sh` and
`brreg-import-downloads-from-tmp.sh` accept `--valid-from YYYY-MM-DD` or
`--year YYYY`, together with optional `--database NAME`, in either order.
`--year 2024` means `2024-01-01`. An exact date such as
`--valid-from 2024-02-29` is supplied to the legal-unit, establishment and
legal-relationship jobs. Selection slugs use that date's year. Download job
slugs retain their existing format-version names. With explicit validity, both
loaders first read all three target job slugs and refuse any existing
`default_valid_from` mismatch, including NULL. The refusal identifies conflicting
jobs and occurs before setup, definition changes or uploads. Matching or absent
jobs may proceed. A failed preflight query also stops the loader before writes.
Invocations without explicit validity keep their legacy conflict behavior.

Set `USER_EMAIL` to an existing database user. `--help` needs neither an email
nor database contact. Invalid calendar dates, missing values, duplicate options,
mutually exclusive validity options and unknown arguments fail before `sb` runs.

Without explicit validity, selection still uses January 1 of the current year
and downloads still use the execution date. These are compatibility defaults,
not a choice between start-of-year and snapshot-date policy. The owner decision
for STATBUS-591 AC3 remains pending. Transport tests validate argument dispatch,
not database results or real-host import acceptance.

## Core Concepts

The import system is built around several key database tables and concepts:

1.  **Import Definition (`import_definition`)**:
    *   Represents a specific *type* of import (e.g., "Import Legal Units for Current Year", "Import Establishments with Explicit Dates").
    *   Defines the overall behavior, such as the final database operation (`strategy`: `insert_only`, `update_only`, `insert_or_update`) and the structural `mode` (`legal_unit`, `establishment_formal`, `establishment_informal`, `generic_unit`). The `mode` column is `NOT NULL`.
    *   Declaratively specifies how the validity period for imported units is determined via the `valid_time_from` column. This column is a non-nullable `ENUM` (`public.import_valid_time_from`) with two possible values:
        *   `'job_provided'`: The validity period is derived from parameters provided on the `import_job` itself, which can be either a `time_frame_ident` (a row of `public.time_frame`: the live frame, a relative frame or a fixed frame) or explicit `default_valid_from`/`to` dates.
        *   `'source_columns'`: The validity period is derived from `valid_from` and `valid_to` columns present in the source data file.
    *   Is linked to the specific `import_step` records it utilizes via the `import_definition_step` table. All definitions must include the `valid_time` step.
    *   Links together all the necessary components for the chosen steps: source columns, data columns, and mappings.

2.  **Import Step (`import_step`)**:
    *   Represents a logical *step* or *component* available for use within an import definition (e.g., processing `legal_unit` data, handling `physical_location`, linking `external_idents`). Identified by a unique `code` (using `snake_case`).
    *   Has a human-readable `name` for display purposes.
    *   Steps have a defined `priority` which dictates the execution order when multiple steps are included in a definition.
    *   Each step can have an associated `analyse_procedure` and/or `process_procedure` which contain the specific PL/pgSQL logic for that step. Procedure names should generally correspond to the step `code` (e.g., `admin.analyse_legal_unit`, `admin.process_location`).
    *   Can be marked as `is_holistic` (`boolean`, default `false`). Due to the single-worker queue model, this flag's purpose is **not** concurrency control. Its purpose is to ensure **data completeness**. A holistic step's procedure is called only once for the entire dataset, not in batches. This is crucial for steps that require a complete, consistent view of all rows to make a correct decision, such as cross-row validation (e.g., finding a `founding_row_id` across the whole file). A batched procedure, by contrast, only sees a small slice of the data and cannot perform these tasks correctly.

3.  **Definition Steps (`import_definition_step`)**:
    *   A linking table connecting an `import_definition` to the specific `import_step` records it will execute. This allows a definition to use a subset of available steps in the correct order.

4.  **Source Columns (`import_source_column`)**:
    *   Defines the expected columns and their order (`priority`) in the source file (e.g., CSV) for a given `import_definition`.

5.  **Data Columns (`import_data_column`)**:
    *   Declaratively defines the *complete schema* of the intermediate `_data` table created specifically for each import job. This table includes a dedicated `row_id` column (`INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY`) for stable row identification. The `INTEGER` type is sufficient for the number of rows in a single import and is more memory-efficient for batch processing than `BIGINT`.
    *   Specifies which columns (with `purpose='source_input'`) uniquely identify a row (`is_uniquely_identifying`) for the `UPSERT` logic during the prepare step.
    *   Columns have a defined `purpose` (enum `public.import_data_column_purpose`):
        *   `source_input`: Holds data directly mapped from the source file - always `TEXT`.
        *   `internal`: Stores intermediate results from analysis steps, such as looked-up foreign keys (`sector_id`), type-casted values (`typed_birth_date`), context-derived values (`computed_valid_from`), or the intended row action (`operation`, `action`). Data type matches the intermediate value (e.g., `INTEGER`, `DATE`, `public.import_row_action_type`).
        *   `pk_id`: Stores the primary key(s) of the record(s) inserted/updated into a final Statbus table by a `process_procedure` (e.g., `legal_unit_id`, `physical_location_id`, `contact_info_ids`). Data type is typically `INTEGER` or `INTEGER[]`.
        *   `metadata`: Internal columns for tracking row status and errors (`state`, `error`, `last_completed_priority`).
        *   `ignored`: Historical. Until migration 20261201231002, a column of the uploaded file that the job's definition did not map was added to that job's data table as `<column>_raw` with this purpose (STATBUS-545), and listed only in its `definition_snapshot`. Jobs from then keep those columns. A job now lists each column of its file in `public.import_job_column` instead (see "The job's file columns" below), and its data table holds only the columns it uses.
    *   Each data column is linked to an `import_step` that primarily produces or consumes it (via `step_id`). Metadata columns have `step_id = NULL`.

6.  **Mapping (`import_mapping`)**:
    *   Connects an `import_source_column` (or a fixed value/expression) for a specific `import_definition` to an `import_data_column` (found via the steps linked to the definition) with `purpose = 'source_input'`.
    *   Defines how data flows from the uploaded file into the job's intermediate `_data` table.

7.  **Processing Procedures (`analyse_procedure`, `process_procedure`)**:
    *   PL/pgSQL functions linked to `import_step` records.
    *   They contain the actual logic for:
        *   **Analysis (`analyse_procedure`):**
            *   Reads `source_input` columns.
            *   Performs lookups (e.g., finding `sector_id` from `sector_code`), type casting (e.g., `import.safe_cast_to_date`), and validations.
            *   Stores results in `internal` columns (e.g., `sector_id`, `typed_birth_date`).
            *   **Error Handling (JSONB Columns `errors` and `warnings`)**:
                *   Each `analyse_procedure` is authoritative for specific keys within the `errors` and `warnings` JSONB columns. A key typically corresponds to an input data column name (e.g., `sector_code`, `latitude`) or a specific validation type (e.g., `inconsistent_legal_unit`, `invalid_period_source`).
                *   **Hard Errors (`errors` column)**: Critical issues (e.g., malformed mandatory dates, missing essential identifiers for `external_idents` step) that prevent further processing. The `errors`, `warnings`, and `merge_status` columns are defined as `NOT NULL` with a `DEFAULT '{}'::jsonb` to simplify programming logic by removing the need to handle `NULL` values.
                    *   **Error Key Requirement (CRITICAL FOR UI)**: Keys within the `errors` JSONB object **MUST** correspond to the `column_name` of an actual `source_input` `import_data_column` that is relevant to the error. This is essential for the UI to highlight the problematic input field(s) to the user.
                        *   If an error pertains to a single input (e.g., `tax_ident` has an invalid format), the key should be that column's name (e.g., `{"tax_ident": "Invalid format"}`).
                        *   If an error pertains to multiple input columns (e.g., an inconsistency between `tax_ident` and `stat_ident`), the error message **MUST** be repeated under each relevant `source_input` column name (e.g., `{"tax_ident": "Inconsistent identifiers", "stat_ident": "Inconsistent identifiers"}`).
                        *   Generic keys (not matching a `source_input` column) are only permissible if the error is truly systemic and cannot be attributed to any specific input column (e.g., a failure to connect to a required external service during analysis, or if *no* identifiers were provided at all, a key like `external_idents_error` might be used, though associating it with all potential identifier input columns is preferred if possible).
                    *   These populate the `errors` JSONB column with key-value pairs as described above.
                    *   The procedure sets `state = 'error'` and `action = 'skip'`.
                    *   When adding a new hard error, a step should merge its error JSONB object with the existing `dt.errors` (e.g., `dt.errors || new_error_details_jsonb`). `COALESCE` is not needed.
                    *   If a step resolves a hard error it previously reported (or if the condition for the error no longer applies after re-evaluation), it should clear *only its specific key(s)* from the `errors` column (e.g., `dt.errors - 'my_error_key'`). It must not clear keys reported by other steps.
                *   **Soft Errors / Invalid Codes (`warnings` column)**: Non-critical issues where specific input codes (e.g., `sector_code`) are not found, or optional data is malformed but doesn't halt further analysis by other steps.
                    *   These populate the `warnings` JSONB column, typically storing the original problematic value. Keys in `warnings` should also correspond to `source_input` column names (e.g., `{"sector_code": "INVALID_XYZ"}`).
                    *   They do *not* directly set `state = 'error'` or `action = 'skip'`. The row continues analysis.
                    *   `warnings` should be treated as additive. A step appends its new soft errors by merging its `warnings` JSONB object with the existing `dt.warnings` (e.g., `dt.warnings || new_warnings_jsonb`). `COALESCE` is not needed.
                    *   If a step resolves a soft error it previously reported (e.g., an invalid code becomes valid upon re-evaluation or data correction), it should clear *only its specific key(s)* from the `warnings` column (e.g., `dt.warnings - 'my_invalid_code_key'`).
                    *   If a `process_` step relies on a resolved ID that couldn't be derived due to an invalid code, that specific attribute might not be set, or the `process_` step might skip that part of the operation for the row.
            *   The `external_idents` step specifically determines the potential `operation` (`insert`, `replace`, `update`) based on identifier lookups. This column serves two purposes: 1) to provide human-readable insight into the planned action for the primary entity, and 2) for use by "core entity" procedures (e.g., `analyse_legal_unit`) that have business logic which legitimately differs between a patch (`update`) and a full replacement (`replace`). The `analyse_external_idents` step then determines the final `action` based on this `operation`, the job's `strategy`, and any hard errors. A row that passes all analysis steps will have its `action` set to `'use'`, while a row with a hard error will have its `action` set to `'skip'`.
            *   Updates the row's `state` (to `analysing`, or `error` for hard errors), `error` (for hard errors), `warnings` (for soft errors), and `last_completed_priority`.
        *   **Operation (`process_procedure`):** Filters the batch for rows where `action = 'use'`. It then performs the final data synchronization using the `sql_saga.temporal_merge` engine. It does not need to know whether to insert or update; this is determined automatically by `temporal_merge` based on `founding_row_id`. It stores the resulting primary key(s) in the corresponding `pk_id` column and updates the row's `state` (to `processing` or `error` if the DML fails). Rows where `action = 'skip'` are ignored. *Note: Some steps like `external_idents` only perform analysis and do not have a process procedure.*

    *   **Interaction with `sql_saga.temporal_merge`: Two Key Patterns**

        The `temporal_merge` engine is powerful, but its usage within the import system follows two distinct patterns depending on the type of entity being processed. Understanding this distinction is critical.

        1.  **Pattern 1: Top-Level Entities (`legal_unit`, `establishment`)**
            *   **Context**: Top-level entities are identified by natural keys (e.g., `tax_ident`) that are stored in a separate `external_ident` table, not on the `legal_unit` or `establishment` table itself.
            *   **Workflow**: Because the natural key is not directly on the target table, `sql_saga` cannot perform the lookup. Therefore, the lookup **must** happen beforehand.
                *   The `analyse_external_idents` procedure is responsible for querying the `external_ident` table to find the existing surrogate `id` (`legal_unit_id` or `establishment_id`).
                *   This resolved `id` is stored in an internal `_data` table column (e.g., `legal_unit_id`). If no `id` is found, this column remains `NULL`, signaling a new entity.
                *   The `process_legal_unit` (or `process_establishment`) procedure then calls `temporal_merge`, passing the pre-resolved `id` in its source view. The call uses `p_identity_columns => ARRAY['id']` and does **not** use `p_natural_identity_columns`.

        2.  **Pattern 2: Sub-Entities (`stat_for_unit`, `location`, `activity`, `contact`)**
            *   **Context**: Sub-entities are identified by natural keys composed of columns that exist directly on the target table. For example, a `stat_for_unit` record is uniquely identified by its owner (`legal_unit_id` or `establishment_id`) and the type of statistic (`stat_definition_id`).
            *   **Workflow**: This is the preferred and more modern pattern. The `analyse_*` step does **not** look up the existing surrogate ID.
                *   The `analyse_statistical_variables` procedure only validates and casts the incoming stat values. It does not populate a `stat_for_unit_..._id` column.
                *   The `process_statistical_variables` procedure calls `temporal_merge` and provides both the surrogate key (`p_identity_columns => ARRAY['id']`) and the natural key (`p_natural_identity_columns => ARRAY['legal_unit_id', 'establishment_id', 'stat_definition_id']`).
                *   `temporal_merge` uses the natural key to perform the lookup internally, correctly identifying whether to `INSERT` a new sub-entity or `UPDATE` an existing one. This is simpler and more robust.

    *   **Sub-Entity Processing and the Role of `founding_row_id`**:
        The `operation` column (`insert`, `update`) correctly describes the intended operation for the *core entity* (e.g., the `legal_unit`), but it is a monolithic flag for the entire `founding_row_id` group. It is too coarse for related sub-entities like `contact` or `location`, which have their own independent timelines and may need to be inserted even when the main unit is being updated.

        Therefore, a key architectural principle is the logical decoupling of procedures from this column where possible.
        *   **Core Entity Procedures** (e.g., `analyse_legal_unit`): These procedures MAY use the `operation` column if their business logic genuinely depends on the distinction between a new unit (`insert`) and an existing one (`update`). For example, requiring a `name` for an `insert` but not for an `update`.
        *   **Sub-Entity Procedures** (e.g., `process_contact`, `analyse_enterprise_link_for_legal_unit`): These procedures **MUST NOT** read the `operation` column. Instead of checking for `operation = 'insert'`, they must check for `legal_unit_id IS NULL`. Instead of checking for `operation = 'update'`, they must check for `legal_unit_id IS NOT NULL`. This makes their logic more robust and directly tied to the state of the entity ID, rather than an intermediate flag. They follow a more nuanced, two-step logic:

        1.  **Filter for Relevance**: The procedure must first filter the batch for rows where `action = 'use'` AND at least one of its domain-specific columns has data (e.g., at least one non-NULL `email` or `phone` field for `process_contact`). Rows with no relevant data or where `action = 'skip'` are ignored by this step.
        2.  **Delegate to `temporal_merge`**: The filtered, relevant rows are passed to `sql_saga.temporal_merge`. The procedure does **not** need to tell `temporal_merge` whether to `INSERT` or `UPDATE`. This is determined automatically by `temporal_merge`'s internal planner, which uses `p_founding_id_column`.

        The `founding_row_id` is the critical signal. When `temporal_merge` sees a `founding_row_id` for the first time in a batch, it knows to perform an `INSERT`. For any subsequent rows in the batch with the same `founding_row_id`, it knows to perform a temporal `PATCH` or `REPLACE`. This works correctly even if intermediate rows (that had no data for this sub-entity) were filtered out.

        **Concrete Example: A New Legal Unit with Delayed Contact Info**
        Consider a new legal unit imported with two rows. The first establishes the unit, and the second adds contact information while also changing the unit's name.

        **1. Input Data:**
        | row_id | tax_ident | name | valid_from | email |
        | :--- | :--- | :--- | :--- | :--- |
        | 101 | 999888777 | StatBus AS | 2023-01-01 | NULL |
        | 102 | 999888777 | StatBus ASA | 2024-01-01 | 'contact@statbus.no' |

        **2. `analyse_external_idents` -> `_data` table:**
        This step correctly sets the monolithic action for the core legal unit and links the rows.
        | row_id | action | founding_row_id | ... | email |
        | :--- | :--- | :--- | :--- | :--- |
        | 101 | `use` | 101 | ... | NULL |
        | 102 | `use` | 101 | ... | 'contact@statbus.no' |

        **3. `process_legal_unit`:**
        This procedure uses both rows. `temporal_merge` (with `MERGE_ENTITY_REPLACE`) sees the `founding_row_id` and correctly creates a single new legal unit with a two-part history for its `name`. `sql_saga`'s `p_update_source_with_assigned_entity_ids` feature automatically back-fills the new `legal_unit.id` into the `id` column of the procedure's source table.

        **4. `process_contact` (The Nuanced Logic):**
        *   **Filter**: It filters the batch for rows where `action = 'use'` and at least one contact field is not NULL. Row 101 is discarded. Only Row 102 remains.
        *   **Delegate**: It prepares a source table for `temporal_merge` containing only the data from Row 102.
            | legal_unit_id | email | valid_from | valid_until | founding_row_id |
            | :--- | :--- | :--- | :--- | :--- |
            | (new ID) | 'contact@statbus.no'| 2024-01-01 | infinity | 101 |
        *   **`temporal_merge` Executes**: `temporal_merge` receives this single row. It sees `founding_row_id = 101` for the first time *for a contact*. It therefore performs an `INSERT`, creating a new `contact` record that correctly begins its existence on `2024-01-01`.

        This pattern ensures that sub-entities are created only when they have data, and their timelines are managed correctly and independently of the core entity's timeline, all driven by the powerful combination of batch filtering and `temporal_merge`'s `founding_row_id` logic.

    *   **Temporal Slicing Principle**: The system uses a `[valid_from, valid_until)` temporal model, which is inclusive of the start date and exclusive of the end date. This aligns with PostgreSQL's native range types and is managed by the `sql_saga` extension. For human readability and easier interaction with external tools, a synchronized `valid_to` column (representing the inclusive end date) is maintained on all temporal tables by `sql_saga`'s triggers. The `analyse_valid_time` step is responsible for parsing source date columns (`valid_from`, `valid_to`) and populating the internal `derived_valid_from` and `derived_valid_until` columns, which are then used by the `process_*` procedures. A new temporal slice is created in a target table only when core data fields within that specific table change.

        It is critical to distinguish between the validity of the *information* about a unit and the *lifespan* of the unit itself. The `[valid_from, valid_until)` interval defines when a particular row of data is considered true. In contrast, attributes like `birth_date` and `death_date` describe the semantic lifespan of the business entity.

        The import system's primary responsibility is to preserve the source's `[valid_from, valid_until)` timeline exactly as provided. A `death_date` from the source file is treated as just another attribute of the unit for that time slice; it **must not** be used to alter or truncate the `valid_until` value. For example, a unit might have a `death_date` in June 2024, but the information about its final state may be considered valid until December 31, 2024 (i.e., `valid_until = '2025-01-01'`).

        The reporting layer is responsible for interpreting these two distinct concepts. For statistical analysis, a unit's effective end-of-life might be calculated using `COALESCE(death_date, valid_to)` when `valid_to` is not infinity. This allows reporting to infer a death when one isn't explicitly stated, but it correctly respects the `valid_until` period even when a `death_date` is present.
    *   These procedures operate on batches of rows identified by an array of their `row_id` values (e.g., `INTEGER[]`). The `row_id` is a stable, dedicated identifier within the job-specific `_data` table, used instead of PostgreSQL's system column `ctid` because `ctid` can change during row updates or table maintenance, making it unreliable for this multi-stage process. When these `row_id`s are temporarily stored (e.g., in a `TEMP TABLE` for batch processing), the column holding them in the temporary table is typically named `data_row_id` for clarity. They use `FOR UPDATE SKIP LOCKED` when selecting batches to handle concurrency.

8.  **Import Job (`import_job`)**:
    *   Represents a specific instance of an import, created by a user based on an `import_definition`.
    *   The way validity dates are provided depends on the `import_definition`'s `valid_time_from` value:
        *   If `'job_provided'`, the job **must** have either a `time_frame_ident` or explicit `default_valid_from`/`to` dates.
        *   If `'source_columns'`, the job **must not** provide `time_frame_ident` or `default_valid_from`/`to`.
    *   Allows for job-specific configuration, such as `analysis_batch_size` and `processing_batch_size`, which independently control the number of rows processed in a single transaction during the analysis and processing phases, respectively.
    *   Tracks the overall state. The `import_job_state` enum includes:
        *   `waiting_for_upload`: Initial state. Job created, awaiting file upload.
            *   *Transition*: User uploads data to the job's `_upload` table. An `AFTER INSERT` trigger on this table changes the job state to `upload_completed` if rows were inserted.
        *   `upload_completed`: File uploaded. The `import_job_state_change_after` trigger enqueues the job for processing.
            *   *Transition*: Worker (`admin.import_job_process`) picks up the job and transitions it to `preparing_data`.
        *   `preparing_data`: Worker is executing `admin.import_job_prepare` to move and transform data from `_upload` to `_data` table. Rows in `_data` are set to `pending` state.
            *   *Transition*: After `admin.import_job_prepare` completes, worker transitions job to `analysing_data`. Rows in `_data` are updated from `pending` to `analysing`.
        *   `analysing_data`: Worker is executing `admin.import_job_analysis_phase()`. Individual rows in `_data` are in `analysing` state for the entire duration of this phase.
            *   *Transition (Success, Review Needed)*: When `import_job_analysis_phase` returns `false` (signaling all analysis steps for all rows are complete), the job's review mode (`job.review`, type `public.import_review_mode`) decides: `always`; `if_warnings_or_errors` (the default) when analysis found warnings or errors; `if_errors` when it found errors; `never` not at all. When review is needed, all non-error rows are updated from `analysing` to `analysed` and the job transitions to `waiting_for_review`.
            *   *Transition (Success, No Review)*: Otherwise all non-error rows are updated from `analysing` to `processing` (and `last_completed_priority` reset). The job then transitions to `processing_data`.
            *   *Transition (Failure)*: If a fatal error occurs during the analysis phase (e.g., in a step procedure), the job's `error` field is set, and it transitions to `finished`.
        *   `waiting_for_review`: Analysis complete, job requires user approval/rejection. Rows in `_data` that passed analysis are in `analysed` state.
            *   *Transition (Approved)*: User approves, choosing which rows go in (`import_job.approved_rows`, type `public.import_job_approved_rows`): `ok` ("Approve OK rows") only rows with neither error nor warning, or `ok_and_warning` ("Approve OK and warning rows", the default when none is named) every row without an error. Job state changed to `approved`; `approved_by_user_id` records who chose. The `import_job_state_change_after` trigger enqueues the job.
            *   *Transition (Rejected)*: User rejects. Job state changed to `rejected` (typically via API call).
        *   `approved`: User approved the analysed changes.
            *   *Transition*: Worker picks up the job. Approved for `ok` rows, the `analysed` rows with a warning are held back: `action = 'skip'`, `state = 'error'` like every row that does not go in, with no error of their own and their warnings kept; `held_back_warning_row_count` counts them (`error_count` does not), and the data page lists and downloads them as "held back" to fix and load again. Rows in `_data` (that were `analysed` and have no `error`) are updated to `processing` (and `last_completed_priority` reset). Job transitions to `processing_data`.
        *   `rejected`: User rejected the analysed changes.
            *   *Transition*: Worker picks up the job and transitions it to `finished`. No data is processed into final tables.
        *   `processing_data`: Worker is executing `admin.import_job_processing_phase()`. Individual rows in `_data` are in `processing` state.
            *   *Transition (Success)*: When `import_job_processing_phase` returns `false` (signaling no more batches are found), the job transitions to `finished`. Rows that were successfully processed are in the `processed` state.
            *   *Transition (Failure)*: A fatal batch or holistic error sets the job's `error` and transitions it to `failed`.
        *   `finished`: Terminal state after successful processing, rejection or an analysis error. Inspect the job's `error` and row outcomes to distinguish them.
        *   `failed`: Import processing stopped with a fatal error. Diagnostics remain on the job and affected rows.
    *   Manages the job-specific tables (`_upload`, `_data`).
    *   Keeps a snapshot of the import definition and related tables in the `definition_snapshot` JSONB column.
    *   Processed asynchronously by the `worker` system. The worker system uses a single-threaded model for the `import` queue, meaning only one worker processes jobs from this queue at a time. This serializes job processing and prevents database-level race conditions between different jobs or steps. The primary purpose of batching is to keep transactions small and provide granular progress updates, not to enable parallel processing within a job.

9.  **Job-Specific Tables & Snapshot**:
    *   These job-specific tables are created in the `public` schema to allow them to be queried via the PostgREST API, for example, to display row data in the UI.
    *   `<job_slug>_upload`: Stores the raw data exactly as uploaded from the source file: every column of the file's header. It has a column for each `import_source_column`, and one for each other column the header names (added when the job states its columns).
    *   **The job's file columns (`public.import_job_column`)**: Each column of the file, once, with what the job does with it (`public.import_job_column_use`): `used` (the definition reads it into `data_column`), `ignored` (the definition names it and skips it on purpose, `import_mapping.is_ignored`), `unknown` (the definition does not know it; `reason` names a known cause such as a disabled statistical variable or identifier type) or `filled_by_job` (the job fills that value itself, e.g. `valid_from`/`valid_to` of a job dated by its time frame). The job states them from the header before any row arrives, through `public.import_job_accept_upload_columns` (the upload page and the upload route call it; a script calls it before its `\copy`). That also refuses a header without what the definition's strategy requires (`import_data_column.file_requires`). `public.import_job_preview_columns` gives the same answer without stating it, for the upload page. The upload table refuses rows until the columns are stated. `public.import_job_clone_settings_and_upload` states its source's columns again, read against the definition as it is now, and copies the source's uploaded rows; `public.import_job_clone_settings` makes a job with the same settings that waits for a new file.
    *   `<job_slug>_data`: The intermediate table structured according to `import_data_column`: the data the job uses. `admin.import_job_prepare` copies only the job's `used` file columns (and the values the job fills itself) into it, so a file column the job does not use stays in `_upload` only, and what the data table shows is what is imported. This table includes a dedicated `row_id` column (`INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY`) for stable row identification throughout the import process. It holds source data (`source_input`), analysis results (`internal`, including `operation` and `action`), final primary keys (`pk_id`), and row-level state and progress (`last_completed_priority`). The row-level state is managed by the `public.import_data_state` enum:
        *   `pending`: Initial state for a row after data is moved from `_upload` to `_data` by `admin.import_job_prepare`.
        *   `analysing`: The row is currently being processed by one of the `analyse_procedure`s for an import step.
        *   `analysed`: The row has successfully completed all analysis steps and is awaiting user review (see the job's review mode above). A job that needs no review moves its rows directly from `analysing` to `processing` (or `error`).
        *   `processing`: The row is currently being processed by one of the `process_procedure`s for an import step (after analysis is complete and, if applicable, approved).
        *   `processed`: The row has been successfully imported into the final target Statbus table(s).
        *   `error`: A hard, unrecoverable error occurred for this row during either the analysis or processing phase. The row's `action` column is typically set to `skip`, and details are logged in its `errors` JSONB column.
    *   `generic_unit`: Used for operations that apply to any pre-existing unit type, such as updating statistical variables. These definitions typically do not create new units but modify existing ones identified by external identifiers.
    *   `definition_snapshot` (JSONB column in `public.import_job`): Captures the complete state of an `import_definition` and its related entities at job creation. This ensures immutable processing. The structure is a JSONB object with keys corresponding to the source tables/views:
        *   `import_definition`: A JSON representation of the `public.import_definition` row.
        *   `time_frame` (optional): If the job names a `time_frame_ident`, a JSON representation of that `public.time_frame` row as it was when the job was created.
        *   `import_step_list`: An array of `public.import_step` JSON objects for the definition.
        *   `import_data_column_list`: An array of `public.import_data_column` JSON objects for the definition's steps.
        *   `import_source_column_list`: An array of `public.import_source_column` JSON objects for the definition.
        *   `import_mapping_list`: An array of enriched mapping objects, each containing the mapping, source column, and target data column records.

## Identifier mismatches and the identifier correction job

Other imports never change or remove a stored identifier (`public.external_ident`). A row whose identifiers find one unit but give another identifier a value that differs from the one stored on that unit fails with an identifier mismatch. Those rows are the job's identifier mismatches (`public.import_job_identifier_mismatches`, counted by `job.identifier_mismatch_count`). A row whose identifiers find two units fails with an Identifier conflict (`public.import_job_identifier_conflicts`, counted by `job.identifier_conflict_count`). Both read the stored identifiers now, through `import.job_identifier_findings`.

The Download menu sorts a job's failed rows by the kind their error message leads with, under the same name: **Identifier mismatch** (the file below), **Identifier conflict** (the rows as uploaded, with their errors, `<slug>-identifier-conflict.csv`) and **Other errors** (`<slug>-other-errors.csv`).

1.  **Download**: the failed job's Download menu (and the command palette, Download job) offers "Identifier mismatch" as CSV or Excel (`<slug>-identifier-mismatch.csv`, Excel with a "What now" sheet). One line per failed row (`public.import_job_identifier_mismatch_file`). Its header is `public.import_job_identifier_mismatch_columns`: `failed_row`, `unit_type`, `name`, the identifiers that agree, then for each identifier type that differs `<code>_existing` (stored), `<code>_upload` (the failed file's value) and `<code>` (empty), and `notes`.
2.  **Correct**: for each line the person writes the right value in `<code>`. That one value decides:
    *   the stored value: the failed file was wrong. Nothing stored changes.
    *   the file's value, or another: the stored value was wrong. The correction job changes it, and a note is required.
    *   Either way, the right value goes into a copy of row `failed_row` when the corrections are applied.
    *   Left empty, the line is not decided: it changes nothing (a warning, action skip).
3.  **Identifier correction job**: "Create job to correct identifiers" (command palette) makes a job of the `identifier_correction` definition (mode `identifier_correction`, Update only, no time frame). Made on the failed job's page, it is derived from that job (`import_job.derived_from_job_id`). Its file needs at least one `<code>_existing`/`<code>` pair. Every identifier the line gives must name the same unit, of the line's `unit_type`. The job changes each identifier whose right value differs from the stored value in `<code>_existing`, in one batch, so two units can swap values; a value another unit holds is refused unless that unit gives it up in the same job. Lines about the same unit (a failed file's periods) may give it the same right value, which changes it once. A line without `failed_row` only changes the register, so a right value equal to the stored one is an error there. Empty clears (Advanced): an empty `<code>` removes the identifier, as long as the unit keeps one. Each change is added to the unit's notes (`public.unit_notes`): `<code> <old> → <new>: <note>`; the notes are the history, old values are not kept elsewhere.
4.  **Apply corrections**: the finished correction job's page shows what it changed and **Apply corrections to job X** (and Not now, remembered only in the browser; the command palette always offers it). `public.import_job_apply_identifier_corrections(job, correction_job)` makes a new job derived from the failed job with its rows that failed on an identifier (`public.import_job_identifier_error_rows`) and the rows the correction job's lines name in `failed_row`, each keeping its row number (`public.import_job_clone_settings_and_upload` with `p_row_ids`), writes each line's right values into the copy's file columns, and runs it. The failed job is never changed. Once a job is made from the failed job after the correction job (`public.corrections_applied_job`), the page says "Applied to job X" and the job list tones the correction job down. Applied again, it makes another copy. "Clone identifier error rows…" (command palette) runs the rows that failed on an identifier again without a correction job, after corrections made on the units' pages.

## Import Process Flow

1.  **Job Creation**: A user selects an `import_definition` via the UI and creates a new `import_job`.
    *   The system generates the job-specific `_upload` and `_data` tables based on the definition metadata. The `_data` table will include a `row_id` column.
    *   The `definition_snapshot` column in `import_job` is populated.
    *   The job starts in the `waiting_for_upload` state.
2.  **Upload**: The user uploads a source file (e.g., CSV). Its header is stated first (`public.import_job_accept_upload_columns`, filling `public.import_job_column`).
    *   Data is copied into the job's `_upload` table as it is.
    *   The job state transitions to `upload_completed`.
3.  **Worker Processing (`admin.import_job_process`)**: The worker picks up the job.
    *   **Prepare (`admin.import_job_prepare`)**:
        *   Reads the enriched `import_mapping_list` from the `definition_snapshot`. Each item in this list now directly contains the `import_mapping` record, the associated `import_source_column` record (if applicable), and the `import_data_column` record.
        *   Constructs an `UPSERT` statement to move data from the `_upload` table into the `_data` table.
        *   **Crucially, only `source_input` data columns that have a corresponding entry in `import_mapping_list` are included in the `INSERT` and `SELECT` clauses.** The order of columns is determined by the order of mappings (e.g., `ORDER BY mapping.id`).
        *   The `ON CONFLICT` clause uses `target_data_column`s (from the mapping items) that are marked `is_uniquely_identifying`.
        *   The `DO UPDATE SET` clause updates all inserted columns that are not part of the conflict key.
        *   Sets initial row state to `pending` and `last_completed_priority` to 0 in the `_data` table for all newly inserted/updated rows.
        *   Job state moves to `preparing_data`. The worker is rescheduled.
    *   **Analyse (`admin.import_job_analysis_phase`)**:
        *   Job state moves to `analysing_data`.
        *   The function finds the first available step with pending work and processes **a single batch** (or the entire dataset for a holistic step) for that step within one transaction.
        *   If any work is found and processed, the function **immediately returns `true`**, signaling that the job should be rescheduled. This ensures each transaction is small and focused. The worker will be called again to process the next batch or the next step.
        *   If a full pass over all steps finds no pending work, the function returns `false`, signaling that the phase is complete.
        *   After each transaction, the parent `import_job_process` procedure performs a **Progress Recount**: It recounts `completed_analysis_steps_weighted` to update the job's `analysis_completed_pct` value. The row-level state is **not** changed until the entire phase is complete.
            *   The procedure performs lookups/validations, updates `internal` columns, `error` (for hard errors), and `warnings` (for soft errors).
            *   **Error Handling Rule for Analysis Procedures**:
                *   **Hard Errors**: If an `analyse_procedure` detects a critical error that makes the row unprocessable for its specific domain (or subsequent domains that depend on its output), it *must*:
                    *   Populate the `errors` JSONB column with details, merging with existing errors (e.g., `dt.errors || jsonb_build_object('my_error_key', 'description')`). The *key* in this JSONB object is the definitive record of which step and which field caused the error.
                    *   Set the row's `state` to `'error'`.
                    *   Set the row's `action` to `'skip'::public.import_row_action_type`.
                    *   **Critically, `last_completed_priority` must always be advanced to the current step's priority for all rows in a batch.** This includes rows that generate errors, were already skipped, or have no data for the step. This is the only mechanism that guarantees every row makes progress through the analysis pipeline, preventing the worker from getting stuck in an infinite loop.
                *   **Soft Errors / Invalid Codes**: If an `analyse_procedure` detects a non-critical issue (e.g., an unresolvable `sector_code`), it should:
                    *   Populate the `warnings` JSONB column, merging with existing invalid codes (e.g., `dt.warnings || jsonb_build_object('my_code_key', 'original_value')`).
                    *   It should *not* set `state = 'error'` or `action = 'skip'` solely for this reason.
                    *   The row's `state` remains `'analysing'` (or proceeds as normal).
                    *   `last_completed_priority` is advanced.
            *   If no hard error is found by the current step, it updates `last_completed_priority = step.priority`. The `state` remains `'analysing'` (or advances if this is the last analysis step for the row). The `operation` ('insert' or 'update') and `action` ('use') determined by `analyse_external_idents` (or potentially modified to 'skip' by a prior analysis step that found a hard error) is preserved if no new hard error is found by the current step.
            *   When a step successfully processes data or resolves a previously reported issue, it should clear *only its specific keys* from the `errors` and `warnings` columns (e.g., `dt.errors - 'my_error_key'`, `dt.warnings - 'my_code_key'`). This ensures that errors or invalid codes reported by other steps are preserved.
            *   **Validation steps that only reject rows.** Two steps exist purely to fail bad rows early, before identifier lookups (priority 15) spend work on them: `length_limits` (priority 11, overlong values) and `date_consistency` (priority 12, STATBUS-461). `date_consistency` enforces that a unit's life must overlap the validity period of every row that claims it: the row is a hard error iff `birth_date >= valid_until` (born on or after the period ends) or `death_date <= valid_from` (died on or before the period starts). It is an overlap rule, not containment: a birth inside the period (`birth_date > valid_from`) or a death inside it (`death_date < valid_until`) is legal. Its error keys are real `source_input` columns, with the same human-readable message repeated under each: `birth_date_raw` and `valid_to_raw` for a birth after the period, `death_date_raw` and `valid_from_raw` for a death before it, so the job data page shows the field labels and the row is filterable as errored. The message names the row, the unit (name and identifiers), the dates and the period. The step sets `state = 'error'` and `action = 'skip'`, so exactly the offending rows are skipped while the rest of the file imports and the job still finishes. It casts the raw birth and death strings itself with `import.safe_cast_to_date` (the core unit step reports unparseable dates as warnings later), and it clears only its own keys when the condition no longer holds. It must run before `external_idents`: that step groups the rows of a new unit under a `founding_row_id`, and skipping a group's founding row afterwards would leave its valid siblings without a founder. It is linked to every definition that imports units (legal units, formal and informal establishments, both `source_columns` and `job_provided`).
            *   **Birth before the unit's first period (warning, STATBUS-580).** History counts a birth only when a unit's existence starts at its `birth_date` (STATBUS-558): existence starts at the later of `valid_from` and `birth_date`. A unit born 2023-03-01 whose first period starts 2023-05-07 is therefore counted as added in May and never as born. The `legal_unit` and `establishment` analyse steps warn on such a row under `valid_from_raw`, the field to correct (the birth date is the fact), when the birth date is earlier than `valid_from` in the same calendar year and the row starts the unit's timeline: no other row of the unit in the file (same `founding_row_id`) and no stored version of the unit starts earlier. Later pieces of a timeline are not warned, because they start after an earlier piece by design. A birth in an earlier year is not warned: a long-lived unit whose history in the register starts later is normal. The row still imports. The warning names the birth date and asks the user to set `valid_from` to it if the unit existed from birth; its explanation says the unit is counted as added in the month of `valid_from` and is missing from that year's births.
            *   *Note: The `edit_info` step populates `edit_by_user_id` and `edit_at`. The `analyse_external_idents` step is primarily responsible for determining the initial `operation` and `action` based on identifier lookups and job strategy. It also identifies hard errors related to identifiers, including "unstable identifiers." An unstable identifier error occurs if an input row identifies an existing unit but attempts to *change the value* of one of its existing external identifiers of a specific type; this results in `action = 'skip'`. Adding a new identifier type to an existing unit, or omitting an identifier type (which might imply removal by a `process_` step), are not considered unstable identifier errors by this specific check.*
    *   **Process (`admin.import_job_processing_phase`)**:
        *   The orchestrator calls this procedure, which is in its **batch-driven** mode.
        *   It selects a batch of rows from the `_data` table that are in the `processing` state.
        *   It calls a helper procedure (`admin.import_job_process_batch`) that, within a **single transaction**, executes *all* `process_procedure`s for that batch in priority order.
        *   If any step fails, the entire transaction for that batch is rolled back, guaranteeing atomicity.
        *   If the transaction succeeds, the rows in the batch are marked as `processed`.
        *   This continues until no more rows are in the `processing` state, at which point the job transitions to `finished`.

## Defining a New Import Type

Creating a new import type involves defining the metadata in the database:

1.  **Define Steps (`import_step`)**: Identify the logical steps required for the import (e.g., 'legal_unit', 'physical_location', 'establishment'). Define a unique `code` (using `snake_case`) and a human-readable `name` for each. Assign priorities and specify the names of the (yet to be created) `analyse_procedure` and `process_procedure` for each step (e.g., `admin.analyse_legal_unit`, `admin.process_legal_unit`).
2.  **Define Data Columns (`import_data_column`)**: For the new `step_id`, define *all* columns needed in the intermediate `_data` table:
    *   Columns for each piece of data coming directly from the source file (`purpose='source_input'`, `column_type='TEXT'`). Link each to the relevant `import_step` via `step_id`.
    *   Columns to store intermediate results from analysis steps (`purpose='internal'`, `column_type` matching the expected data type, e.g., `INTEGER`, `DATE`, `NUMERIC`, `public.import_row_action_type`). Link each to the `import_step` (via `step_id`) that produces it. *Includes audit columns like `edit_by_user_id`, `edit_at` produced by the `edit_info` step, and the `operation` and `action` columns produced by `external_idents`.*
    *   Columns to store the final inserted/updated primary keys (`purpose='pk_id'`, `column_type` usually `INTEGER` or `INTEGER[]`). Link each to the `import_step` (via `step_id`) that performs the final database operation.
    *   Set `is_uniquely_identifying = true` for the `source_input` data columns (belonging to the relevant step) that form the unique key for the prepare step's UPSERT logic.
    *   Remember that the `_data` table will also have a system-managed `row_id` column for stable row identification during processing.

3.  **Implement Procedures**: Write the PL/pgSQL functions named in the `import_step` records (`analyse_procedure`, `process_procedure`). These functions must:
    *   Accept `(p_job_id INT, p_batch_row_ids INTEGER[], p_step_code TEXT)`.
        *   The `p_step_code` is the `code` of the `import_step` being processed, allowing the procedure to be aware of its context.
        *   `p_batch_row_ids` is an array of `row_id`s for the current batch. **For holistic steps (`is_holistic = true`), this parameter will be `NULL`**. The procedure must detect this and query for its own rows.
        *   The `row_id`s for a single import are `INTEGER`, and batch arrays are consistently `INTEGER[]`. This is distinct from the `worker.tasks` queue, which uses `BIGINT` for its own `id` to ensure long-term scalability across the entire system.
    *   Read `definition_snapshot` from `import_job` if needed.
    *   Determine the job-specific `_data` table name.
    *   Read from/write to the `_data` table using dynamic SQL and `p_batch_row_ids` (e.g., `WHERE row_id = ANY(p_batch_row_ids)`).
    *   Perform logic (lookups, validation, casting for analysis; final DML using audit info and `action` from `_data` for processing).
    *   Correctly update `last_completed_priority`, `state`, `action` (for hard errors), `errors` (for hard errors), and `warnings` (for soft errors) columns in `_data`, adhering to the key management principles (each step manages its own keys, `warnings` is additive, `errors` is merged, and specific keys are cleared upon resolution).
    *   **Error Handling Rule for Analysis Procedures (reiteration)**:
        *   **Hard Errors**: Set `state = 'error'`, `action = 'skip'`, populate `errors` JSONB (merging with existing errors). `last_completed_priority` is advanced to the current step's priority. (Note: The `analyse_external_idents` step specifically flags attempts to *change an existing identifier's value* for an identified unit as a hard error, setting `action='skip'`. Adding new identifier types or omitting existing ones are not flagged by this specific "unstable identifier" check.)
        *   **Soft Errors**: Populate `warnings` JSONB (merging with existing invalid codes). Do *not* set `state = 'error'` or `action = 'skip'` solely for this. `last_completed_priority` advances.
        *   **Clearing Errors**: If a condition is resolved, clear only the step-specific keys from `errors` and/or `warnings`.
    *   Handle batch-wide errors (e.g., constraint violation during a batch DML in a `process_procedure`) by marking all rows identified by `p_batch_row_ids` as error (and action='skip') in the `_data` table and potentially failing the job.
4.  **Create Definition (`import_definition`)**: Create a record defining the overall import (e.g., slug='legal_unit_import', name='Legal Unit Import', strategy='insert_or_update'). Set `valid=false` initially.
5.  **Link Steps to Definition (`import_definition_step`)**: Insert records into `import_definition_step` linking the new `definition_id` to the `step_id`s of the chosen `import_step` records defined in step 1.
6.  **Define Source Columns (`import_source_column`)**: Define the expected columns in the source file and their order (`priority`) for this definition. These should cover the `source_input` data columns required by the *linked steps*.
7.  **Define Mappings (`import_mapping`)**: Create records linking each `import_source_column` (or a fixed `source_value`/`source_expression`) for this `definition_id` to its corresponding `import_data_column` (found via the linked steps, where `purpose='source_input'`). Ensure all necessary `source_input` columns for the linked steps are mapped.
8.  **Set Definition Valid**: Once steps 1-7 are complete and tested, update the `import_definition` record: `SET valid = true, validation_error = NULL`. This allows users to create `import_job`s based on this definition.

## Monitoring Imports

The progress of an import job can be monitored via:

*   The `public.import_job` table. This provides progress tracking for each phase:
    *   **Analysis Phase**: A granular, step-by-step progress percentage (`analysis_completed_pct`) is calculated using a "weighted step" system. The currently executing step is available via `current_step_code`. The `analysis_rows_per_sec` metric is calculated only upon phase completion, using `total_rows`. For a granular "x of y" progress display, the UI can derive an equivalent row count from `analysis_completed_pct`.
    *   **Processing Phase**: Progress (`import_completed_pct`, `imported_rows`) is updated atomically as each batch completes all processing steps.
*   The job-specific `_data` table (row-level state, errors, `last_completed_priority`, `action`, and individual `row_id`s).
*   The `public.get_import_job_progress(job_id)` function, which provides a JSON summary including row state counts.
*   The application UI, which uses these sources to display progress.

# Example: Defining an Import for Legal Units

Let's illustrate how to define an import for `legal_unit` data using the system. Assume we want an import definition named `legal_unit_explicit_dates` that takes a CSV with explicit `valid_from` and `valid_to` dates.

1.  **Identify Required Steps (`import_step`)**: We need steps to handle:
    *   Populating audit info (`edit_info`, priority 100).
    *   Validity period (`valid_time`, priority 10).
    *   Field length limits (`length_limits`, priority 11) and unit life versus validity period (`date_consistency`, priority 12), both validation-only.
    *   External identifiers (e.g., `tax_ident`) to find/create the `legal_unit` and determine the `operation` and `action` (`external_idents`, priority 15).
    *   Linking to an enterprise (`enterprise_link_for_legal_unit`, priority 18).
    *   Core `legal_unit` data (`legal_unit`, priority 20).
    *   Physical location (`physical_location`, priority 30).
    *   Postal location (`postal_location`, priority 40).
    *   Primary activity (`primary_activity`, priority 50).
    *   Secondary activity (`secondary_activity`, priority 60).
    *   Contact info (`contact`, priority 70).
    *   Statistical variables (`statistical_variables`, priority 80).
    *   Tags (`tags`, priority 90).
    *   Metadata (`metadata`, priority 110).

2.  **Define Data Columns (`import_data_column`)**: For this definition, we need columns in the `_data` table associated with the chosen steps (linked via `step_id`):
    *   **`edit_info` step:**
        *   `edit_by_user_id` (purpose: `internal`, type: `INTEGER`)
        *   `edit_at` (purpose: `internal`, type: `TIMESTAMPTZ`)
    *   **`external_idents` step:**
        *   `tax_ident` (purpose: `source_input`, type: `TEXT`, uniquely_identifying: `true`) - *Dynamically generated `import_data_column`. Its `column_name` ("tax_ident") matches an `external_ident_type.code`.*
        *   `stat_ident` (purpose: `source_input`, type: `TEXT`) - *Dynamically generated `import_data_column`. Its `column_name` ("stat_ident") matches an `external_ident_type.code`.*
        *   ... (other dynamic external ident columns, where `column_name` matches an `external_ident_type.code`)
        *   `legal_unit_id` (purpose: `pk_id`, type: `INTEGER`) - *Resolved internal ID of the unit identified.*
        *   `establishment_id` (purpose: `pk_id`, type: `INTEGER`) - *Resolved internal ID of the unit identified.*
        *   `operation` (purpose: `internal`, type: `public.import_row_operation_type`) - *Determined operation (insert/replace/update) based on identifier lookups. Used for human insight and by core entity procedures.*
        *   `action` (purpose: `internal`, type: `public.import_row_action_type`) - *Determined final action based on operation and job strategy.*
    *   **`enterprise_link_for_legal_unit` step:**
        *   `enterprise_id` (purpose: `internal`, type: `INTEGER`)
        *   `primary_for_enterprise` (purpose: `internal`, type: `BOOLEAN`) -- Renamed from is_primary for consistency
    *   **`valid_time` step:**
        *   `valid_from` (purpose: `source_input`, type: `TEXT`)
        *   `valid_to` (purpose: `source_input`, type: `TEXT`)
        *   `derived_valid_from` (purpose: `internal`, type: `DATE`)
        *   `derived_valid_after` (purpose: `internal`, type: `DATE`)
        *   `derived_valid_to` (purpose: `internal`, type: `DATE`)
    *   **`legal_unit` step:**
        *   `name` (purpose: `source_input`, type: `TEXT`)
        *   `birth_date` (purpose: `source_input`, type: `TEXT`)
        *   `death_date` (purpose: `source_input`, type: `TEXT`) -- Added
        *   `sector_code` (purpose: `source_input`, type: `TEXT`)
        *   `unit_size_code` (purpose: `source_input`, type: `TEXT`) -- Added
        *   `status_code` (purpose: `source_input`, type: `TEXT`)
        *   `legal_form_code` (purpose: `source_input`, type: `TEXT`)
        *   `data_source_code` (purpose: `source_input`, type: `TEXT`)
        *   `legal_unit_id` (purpose: `pk_id`, type: `INTEGER`) - *This step performs the final insert/update.*
        *   `sector_id` (purpose: `internal`, type: `INTEGER`)
        *   `unit_size_id` (purpose: `internal`, type: `INTEGER`) -- Added
        *   `status_id` (purpose: `internal`, type: `INTEGER`)
        *   `legal_form_id` (purpose: `internal`, type: `INTEGER`)
        *   `data_source_id` (purpose: `internal`, type: `INTEGER`)
        *   `typed_birth_date` (purpose: `internal`, type: `DATE`)
        *   `typed_death_date` (purpose: `internal`, type: `DATE`) -- Added
        *   `enterprise_id` (purpose: `internal`, type: `INTEGER`) -- Populated by enterprise_link_for_legal_unit step
        *   `primary_for_enterprise` (purpose: `internal`, type: `BOOLEAN`) -- Populated by enterprise_link_for_legal_unit step
    *   **`physical_location` step:**
        *   `physical_address_part1` (purpose: `source_input`, type: `TEXT`)
        *   `physical_postcode` (purpose: `source_input`, type: `TEXT`)
        *   `physical_region_code` (purpose: `source_input`, type: `TEXT`)
        *   ... (other physical location source/internal/pk_id columns)
        *   `physical_location_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`postal_location` step:**
        *   `postal_address_part1` (purpose: `source_input`, type: `TEXT`)
        *   ... (other postal location source/internal/pk_id columns)
        *   `postal_location_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`primary_activity` step:**
        *   `primary_activity_category_code` (purpose: `source_input`, type: `TEXT`)
        *   `primary_activity_category_id` (purpose: `internal`, type: `INTEGER`)
        *   `primary_activity_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`secondary_activity` step:**
        *   `secondary_activity_category_code` (purpose: `source_input`, type: `TEXT`)
        *   `secondary_activity_category_id` (purpose: `internal`, type: `INTEGER`)
        *   `secondary_activity_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`contact` step:**
        *   `web_address` (purpose: `source_input`, type: `TEXT`)
        *   ... (other contact source/pk_id columns)
        *   `contact_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`statistical_variables` step:**
        *   `employees` (purpose: `source_input`, type: `TEXT`) - *Dynamically generated, assumes 'employees' is a stat_definition.code*
        *   ... (other dynamic stat source/pk_id columns)
        *   `stat_for_unit_employees_id` (purpose: `pk_id`, type: `INTEGER`) - *Dynamically generated*
    *   **`tags` step:**
        *   `tag_path` (purpose: `source_input`, type: `TEXT`)
        *   `tag_id` (purpose: `internal`, type: `INTEGER`)
        *   `tag_for_unit_id` (purpose: `pk_id`, type: `INTEGER`)
    *   **`metadata` columns (implicitly added):**
        *   `state` (purpose: `metadata`, type: `public.import_data_state`)
        *   `errors` (purpose: `metadata`, type: `JSONB NOT NULL DEFAULT '{}'`)
        *   `warnings` (purpose: `metadata`, type: `JSONB NOT NULL DEFAULT '{}'`)
        *   `merge_status` (purpose: `metadata`, type: `JSONB NOT NULL DEFAULT '{}'`)
        *   `last_completed_priority` (purpose: `metadata`, type: `INT`)
    *   **And the `row_id` column (implicitly added):**
        *   `row_id` (e.g., `INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY`)

3.  **Implement Procedures**: Write the PL/pgSQL functions for each step (e.g., `admin.analyse_edit_info`, `admin.analyse_external_idents`, `admin.analyse_enterprise_link_for_legal_unit`, `admin.process_legal_unit`, etc.). These functions must:
    *   Accept `(p_job_id INT, p_batch_row_ids INTEGER[], p_step_code TEXT)`.
    *   Read `definition_snapshot` from `import_job` if needed.
    *   Determine the job-specific `_data` table name.
    *   Read from/write to the `_data` table using dynamic SQL and `p_batch_row_ids` (e.g., `WHERE row_id = ANY(p_batch_row_ids)`).
    *   Perform logic (lookups, validation, casting for analysis; final DML using audit info and `action` from `_data` for processing).
    *   Correctly update `last_completed_priority`, `state`, `action` (if an error occurs during analysis), and `error`/`warnings` columns in `_data`, following the key management and additive principles.
    *   **Error Handling Rule for Analysis Procedures**: If an `analyse_procedure` detects an error making the row unprocessable, it *must* set `state = 'error'`, `action = 'skip'`, and store details in the `error` JSONB column (merging with existing errors). `last_completed_priority` should be advanced to the current step's priority. Soft errors are added to `warnings` without setting `state='error'` or `action='skip'`.
    *   Handle batch-wide errors (e.g., constraint violation during a batch DML in a `process_procedure`) by marking all rows identified by `p_batch_row_ids` as error (and action='skip') in the `_data` table and potentially failing the job.
4.  **Create Definition (`import_definition`)**:
    ```sql
    INSERT INTO public.import_definition (slug, name, note, strategy, mode, valid_time_from, valid)
    VALUES ('legal_unit_explicit_dates', 'Legal Unit - Explicit Dates', 'Imports legal units with explicit dates', 'insert_or_update', 'legal_unit', 'source_columns', false); -- Start as invalid
    ```

5.  **Link Steps (`import_definition_step`)**:
    ```sql
    INSERT INTO public.import_definition_step (definition_id, step_id)
    SELECT d.id, s.id
    FROM public.import_definition d
    JOIN public.import_step s ON s.code IN ( -- Use code here
        'external_idents', 'enterprise_link_for_legal_unit', 'valid_time', 'legal_unit',
        'physical_location', 'postal_location', 'primary_activity', 'secondary_activity',
        'contact', 'statistical_variables', 'tags', 'edit_info', 'metadata'
    )
    WHERE d.slug = 'legal_unit_explicit_dates';
    ```

6.  **Define Source Columns (`import_source_column`)**:
    ```sql
    INSERT INTO public.import_source_column (definition_id, column_name, priority)
    SELECT d.id, v.col, v.pri
    FROM public.import_definition d
    CROSS JOIN (VALUES
        ('tax_ident', 1), ('valid_from', 2), ('valid_to', 3), ('name', 4),
        ('birth_date', 5), ('sector_code', 6), ('status_code', 7), ('legal_form_code', 8),
        ('data_source_code', 9), ('physical_address_part1', 10), ('physical_postcode', 11),
        ('physical_region_code', 12), ('primary_activity_category_code', 13)
        -- Add other source columns as needed...
    ) AS v(col, pri)
    WHERE d.slug = 'legal_unit_explicit_dates';
    ```

7.  **Define Mappings (`import_mapping`)**:
    ```sql
    INSERT INTO public.import_mapping (definition_id, source_column_id, target_data_column_id)
    SELECT
        d.id,
        sc.id,
        dc.id
    FROM public.import_definition d
    JOIN public.import_source_column sc ON sc.definition_id = d.id
    JOIN public.import_definition_step ds ON ds.definition_id = d.id
    JOIN public.import_data_column dc ON dc.step_id = ds.step_id AND dc.column_name = sc.column_name AND dc.purpose = 'source_input'
    WHERE d.slug = 'legal_unit_explicit_dates';
    -- Add mappings for fixed values/expressions if needed, e.g.:
    -- INSERT INTO public.import_mapping (definition_id, source_value, target_data_column_id) ...
    ```

8.  **Set Valid**:
    ```sql
    UPDATE public.import_definition
    SET valid = true, validation_error = NULL
    WHERE slug = 'legal_unit_explicit_dates';
    ```
