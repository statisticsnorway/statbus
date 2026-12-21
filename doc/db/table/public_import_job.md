```sql
                                                                                                                                                                                                                                                                                                                                                            Table "public.import_job"
              Column               |           Type           | Collation | Nullable |                   Default                   | Storage  | Compression | Stats target |                                                                                                                                                                                                                                                                             Description                                                                                                                                                                                                                                                                             
-----------------------------------+--------------------------+-----------+----------+---------------------------------------------+----------+-------------+--------------+---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 id                                | integer                  |           | not null | generated always as identity                | plain    |             |              | 
 slug                              | text                     |           | not null |                                             | extended |             |              | 
 description                       | text                     |           |          |                                             | extended |             |              | 
 note                              | text                     |           |          |                                             | extended |             |              | 
 created_at                        | timestamp with time zone |           | not null | now()                                       | plain    |             |              | 
 updated_at                        | timestamp with time zone |           | not null | now()                                       | plain    |             |              | 
 time_frame_ident                  | text                     |           |          |                                             | extended |             |              | The time frame (public.time_frame.ident) whose period becomes this job's default_valid_from/to when the job is created. A clone keeps the ident and derives the dates again, so a recurring job on live or prev follows the calendar; NULL when the job gives explicit dates or takes them from source columns.
 default_valid_from                | date                     |           |          |                                             | plain    |             |              | 
 default_valid_to                  | date                     |           |          |                                             | plain    |             |              | 
 default_data_source_code          | text                     |           |          |                                             | extended |             |              | 
 upload_table_name                 | text                     |           | not null |                                             | extended |             |              | 
 data_table_name                   | text                     |           | not null |                                             | extended |             |              | 
 priority                          | integer                  |           |          |                                             | plain    |             |              | 
 analysis_batch_size               | integer                  |           | not null | 32768                                       | plain    |             |              | The number of rows to process in a single batch during the analysis phase.
 processing_batch_size             | integer                  |           | not null | 8000                                        | plain    |             |              | The number of rows to process in a single batch during the processing phase. Optimized to 8000 based on benchmark testing (45-50% faster than previous 1280 default).
 definition_snapshot               | jsonb                    |           |          |                                             | extended |             |              | Captures the complete state of an `import_definition` and its related entities at job creation. This ensures immutable processing. The structure is a JSONB object with keys corresponding to the source tables/views:                                                                                                                                                                                                                                                                                                                                             +
                                   |                          |           |          |                                             |          |             |              | - `import_definition`: A JSON representation of the `public.import_definition` row.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                +
                                   |                          |           |          |                                             |          |             |              | - `time_context` (optional): If `valid_time_from = 'time_context'`, a JSON representation of the `public.time_context` row.                                                                                                                                                                                                                                                                                                                                                                                                                                        +
                                   |                          |           |          |                                             |          |             |              | - `import_step_list`: An array of `public.import_step` JSON objects for the definition.                                                                                                                                                                                                                                                                                                                                                                                                                                                                            +
                                   |                          |           |          |                                             |          |             |              | - `import_data_column_list`: An array of `public.import_data_column` JSON objects for the definition's steps.                                                                                                                                                                                                                                                                                                                                                                                                                                                      +
                                   |                          |           |          |                                             |          |             |              | - `import_source_column_list`: An array of `public.import_source_column` JSON objects for the definition.                                                                                                                                                                                                                                                                                                                                                                                                                                                          +
                                   |                          |           |          |                                             |          |             |              | - `import_mapping_list`: An array of enriched mapping objects, each containing the mapping, source column, and target data column records.
 preparing_data_at                 | timestamp with time zone |           |          |                                             | plain    |             |              | 
 analysis_start_at                 | timestamp with time zone |           |          |                                             | plain    |             |              | 
 analysis_stop_at                  | timestamp with time zone |           |          |                                             | plain    |             |              | 
 analysis_completed_pct            | numeric(5,2)             |           |          | 0                                           | main     |             |              | 
 analysis_rows_per_sec             | numeric(10,2)            |           |          |                                             | main     |             |              | 
 current_step_code                 | text                     |           |          |                                             | extended |             |              | 
 current_step_priority             | integer                  |           |          |                                             | plain    |             |              | 
 max_analysis_priority             | integer                  |           |          |                                             | plain    |             |              | 
 total_analysis_steps_weighted     | bigint                   |           |          |                                             | plain    |             |              | 
 completed_analysis_steps_weighted | bigint                   |           |          | 0                                           | plain    |             |              | 
 changes_approved_at               | timestamp with time zone |           |          |                                             | plain    |             |              | 
 changes_rejected_at               | timestamp with time zone |           |          |                                             | plain    |             |              | 
 processing_start_at               | timestamp with time zone |           |          |                                             | plain    |             |              | 
 processing_stop_at                | timestamp with time zone |           |          |                                             | plain    |             |              | 
 total_rows                        | integer                  |           |          |                                             | plain    |             |              | 
 imported_rows                     | integer                  |           |          | 0                                           | plain    |             |              | 
 import_completed_pct              | numeric(5,2)             |           |          | 0                                           | main     |             |              | 
 import_rows_per_sec               | numeric(10,2)            |           |          |                                             | main     |             |              | 
 last_progress_update              | timestamp with time zone |           |          |                                             | plain    |             |              | 
 state                             | import_job_state         |           | not null | 'waiting_for_upload'::import_job_state      | plain    |             |              | 
 error                             | text                     |           |          |                                             | extended |             |              | Why the job failed, as jsonb text keyed by what failed. This is the one place a processing failure is stored, and the rows carry no copy of it. A processing failure is {"processing_failed": {step, batch_seq, batch_count, first_row_id, last_row_id, imported_rows, message, sqlstate, detail, context}}: the step and batch it stopped in, the batch's rows, the rows the batches before it imported (they stay imported), and what the database said. It is stored here only; the rows of the batch get no copy and the data page marks them from it (gwn5mm).
 review                            | import_review_mode       |           | not null | 'if_warnings_or_errors'::import_review_mode | plain    |             |              | When the job stops for review after analysis; see type public.import_review_mode.
 edit_comment                      | text                     |           |          |                                             | extended |             |              | Default edit comment to be applied to records processed by this job.
 expires_at                        | timestamp with time zone |           | not null |                                             | plain    |             |              | Timestamp when the job and its associated data (_upload, _data tables) are eligible for cleanup. Calculated as created_at + import_definition.default_retention_period.
 definition_id                     | integer                  |           | not null |                                             | plain    |             |              | 
 user_id                           | integer                  |           |          |                                             | plain    |             |              | 
 error_count                       | integer                  |           | not null | 0                                           | plain    |             |              | 
 warning_count                     | integer                  |           | not null | 0                                           | plain    |             |              | 
 unique_units                      | boolean                  |           |          |                                             | plain    |             |              | 
 truncate_overlong                 | boolean                  |           | not null | false                                       | plain    |             |              | When true, descriptive columns exceeding their target varchar(N) length                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            +
                                   |                          |           |          |                                             |          |             |              | are truncated to N and a warning is recorded in dt.warnings. When false                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            +
                                   |                          |           |          |                                             |          |             |              | (default), any overlong descriptive value causes dt.state=error +                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  +
                                   |                          |           |          |                                             |          |             |              | dt.errors entry. Identifier columns (external_ident.ident) ALWAYS error                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            +
                                   |                          |           |          |                                             |          |             |              | on overflow regardless of this flag — identifier truncation would                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  +
                                   |                          |           |          |                                             |          |             |              | silently change the operator's primary key.
 warning                           | jsonb                    |           |          |                                             | extended |             |              | Job-level warnings, keyed by data column name (the same keys as the row warnings in the data table). Set by admin.import_job_prepare for each ignored column (purpose 'ignored'): the column is not part of the import definition and its values were not imported. NULL when the job has none.
 empty_cells                       | import_empty_cells       |           | not null |                                             | plain    |             |              | What an empty cell does to a stored value of an existing unit in this job; see the type public.import_empty_cells. Taken from the definition (import_definition.empty_cells) when the job is created without one (admin.import_job_derive).
 empty_cells_cleared_count         | integer                  |           |          |                                             | plain    |             |              | How many stored values of existing units the job clears through empty cells under Empty clears (empty_cells upsert), and how many units an empty status cell returns to the default status, counted when analysis completes (import.count_empty_cells_cleared), so the review can show it before processing. NULL until analysis completes.
 strategy                          | import_strategy          |           | not null |                                             | plain    |             |              | Which units this job may touch: insert_or_update ("Create and update") adds units the register lacks and updates the others; update_only ("Update only") changes units that exist and needs only their identifier in the file. The job's own choice, made under Advanced on the upload page; a job created without one takes its definition's (import_definition.strategy, admin.import_job_derive). Fixed once the file is sent (admin.import_job_strategy_fixed): the file's header was checked against it.
 approved_rows                     | import_job_approved_rows |           |          |                                             | plain    |             |              | Which rows the review approved (public.import_job_approved_rows); NULL until the job is approved. An approval that names no rows approves ok_and_warning.
 approved_by_user_id               | integer                  |           |          |                                             | plain    |             |              | The user who approved the job, and with it chose approved_rows.
 held_back_warning_row_count       | integer                  |           |          |                                             | plain    |             |              | Rows with a warning held back because the job was approved for its OK rows only: the rows with action hold in its data table (public.import_row_action_type); 0 when approved for OK and warning rows, NULL before approval. error_count does not include them.
 stopped_at                        | timestamp with time zone |           |          |                                             | plain    |             |              | When a person cancelled the job (state stopped, which means cancelled; public.import_job_stop); NULL for a job not cancelled.
 stopped_by_user_id                | integer                  |           |          |                                             | plain    |             |              | The user who cancelled the job (public.import_job_stop); NULL when not cancelled or when that user was deleted.
 date_format                       | import_date_format       |           | not null |                                             | plain    |             |              | The form of every date cell in this job's file; see the type public.import_date_format. Taken from the definition (import_definition.date_format) when the job is created without one (admin.import_job_derive).
 rejected_by_user_id               | integer                  |           |          |                                             | plain    |             |              | The user who rejected the job under review (state rejected, then finished; changes_rejected_at says when); NULL when not rejected or when that user was deleted.
 derived_from_job_id               | integer                  |           |          |                                             | plain    |             |              | The job this one was made from: the job a clone copies (public.import_job_clone_settings, public.import_job_clone_settings_and_upload), or the failed job an identifier correction job was created for. Read to offer what follows (Apply corrections to job ...) and shown as "Derived from job #N". Empty when the job was made on its own, or its source was deleted.
Indexes:
    "import_job_pkey" PRIMARY KEY, btree (id)
    "import_job_derived_from_job_id_idx" btree (derived_from_job_id)
    "import_job_slug_key" UNIQUE CONSTRAINT, btree (slug)
    "ix_import_job_approved_by_user_id" btree (approved_by_user_id)
    "ix_import_job_definition_id" btree (definition_id)
    "ix_import_job_expires_at" btree (expires_at)
    "ix_import_job_rejected_by_user_id" btree (rejected_by_user_id)
    "ix_import_job_user_id" btree (user_id)
Check constraints:
    "import_job_default_valid_from_to_consistency_check" CHECK (default_valid_from IS NULL AND default_valid_to IS NULL OR default_valid_from IS NOT NULL AND default_valid_to IS NOT NULL AND default_valid_from <= default_valid_to)
    "import_job_failed_requires_error" CHECK (state <> 'failed'::import_job_state OR error IS NOT NULL)
    "import_job_stopped_has_stopped_at" CHECK ((state::text = 'stopped'::text) = (stopped_at IS NOT NULL))
    "job_parameters_must_match_valid_time_from_mode" CHECK (
CASE (definition_snapshot -> 'import_definition'::text) ->> 'valid_time_from'::text
    WHEN 'job_provided'::text THEN default_valid_from IS NOT NULL AND default_valid_to IS NOT NULL
    WHEN 'source_columns'::text THEN time_frame_ident IS NULL AND default_valid_from IS NULL AND default_valid_to IS NULL
    ELSE true
END)
    "snapshot_has_import_data_column_list" CHECK (definition_snapshot ? 'import_data_column_list'::text)
    "snapshot_has_import_definition" CHECK (definition_snapshot ? 'import_definition'::text)
    "snapshot_has_import_mapping_list" CHECK (definition_snapshot ? 'import_mapping_list'::text)
    "snapshot_has_import_source_column_list" CHECK (definition_snapshot ? 'import_source_column_list'::text)
    "snapshot_has_import_step_list" CHECK (definition_snapshot ? 'import_step_list'::text)
Foreign-key constraints:
    "import_job_approved_by_user_id_fkey" FOREIGN KEY (approved_by_user_id) REFERENCES auth."user"(id) ON DELETE SET NULL
    "import_job_definition_id_fkey" FOREIGN KEY (definition_id) REFERENCES import_definition(id) ON DELETE CASCADE
    "import_job_derived_from_job_id_fkey" FOREIGN KEY (derived_from_job_id) REFERENCES import_job(id) ON DELETE SET NULL
    "import_job_rejected_by_user_id_fkey" FOREIGN KEY (rejected_by_user_id) REFERENCES auth."user"(id) ON DELETE SET NULL
    "import_job_stopped_by_user_id_fkey" FOREIGN KEY (stopped_by_user_id) REFERENCES auth."user"(id) ON DELETE SET NULL
    "import_job_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth."user"(id) ON DELETE SET NULL
Referenced by:
    TABLE "import_job_column" CONSTRAINT "import_job_column_job_id_fkey" FOREIGN KEY (job_id) REFERENCES import_job(id) ON DELETE CASCADE
    TABLE "import_job" CONSTRAINT "import_job_derived_from_job_id_fkey" FOREIGN KEY (derived_from_job_id) REFERENCES import_job(id) ON DELETE SET NULL
    TABLE "import_job_step" CONSTRAINT "import_job_step_job_id_fkey" FOREIGN KEY (job_id) REFERENCES import_job(id) ON DELETE CASCADE
Policies:
    POLICY "import_job_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "import_job_authenticated_select_all" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "import_job_notify_reader_select_all" FOR SELECT
      TO notify_reader
      USING (true)
    POLICY "import_job_regular_user_delete_own" FOR DELETE
      TO regular_user
      USING ((user_id = auth.uid()))
    POLICY "import_job_regular_user_insert_own" FOR INSERT
      TO regular_user
      WITH CHECK ((user_id = auth.uid()))
    POLICY "import_job_regular_user_update_own" FOR UPDATE
      TO regular_user
      USING ((user_id = auth.uid()))
      WITH CHECK ((user_id = auth.uid()))
Not-null constraints:
    "import_job_id_not_null" NOT NULL "id"
    "import_job_slug_not_null" NOT NULL "slug"
    "import_job_created_at_not_null" NOT NULL "created_at"
    "import_job_updated_at_not_null" NOT NULL "updated_at"
    "import_job_upload_table_name_not_null" NOT NULL "upload_table_name"
    "import_job_data_table_name_not_null" NOT NULL "data_table_name"
    "import_job_analysis_batch_size_not_null" NOT NULL "analysis_batch_size"
    "import_job_processing_batch_size_not_null" NOT NULL "processing_batch_size"
    "import_job_state_not_null" NOT NULL "state"
    "import_job_review_not_null" NOT NULL "review"
    "import_job_expires_at_not_null" NOT NULL "expires_at"
    "import_job_definition_id_not_null" NOT NULL "definition_id"
    "import_job_error_count_not_null" NOT NULL "error_count"
    "import_job_warning_count_not_null" NOT NULL "warning_count"
    "import_job_truncate_overlong_not_null" NOT NULL "truncate_overlong"
    "import_job_empty_cells_not_null" NOT NULL "empty_cells"
    "import_job_strategy_not_null" NOT NULL "strategy"
    "import_job_date_format_not_null" NOT NULL "date_format"
Triggers:
    import_job_cleanup BEFORE DELETE OR UPDATE OF upload_table_name, data_table_name ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_cleanup()
    import_job_deleted_release_queued_trigger AFTER DELETE ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_deleted_release_queued()
    import_job_derive_trigger BEFORE INSERT ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_derive()
    import_job_generate AFTER INSERT OR UPDATE OF upload_table_name, data_table_name ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_generate()
    import_job_notify_trigger AFTER INSERT OR DELETE OR UPDATE ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_notify()
    import_job_progress_notify_trigger AFTER UPDATE OF imported_rows, state, completed_analysis_steps_weighted, error_count, warning_count ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_progress_notify()
    import_job_progress_update_trigger BEFORE UPDATE OF imported_rows, completed_analysis_steps_weighted, error_count, analysis_stop_at, processing_stop_at ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_progress_update()
    import_job_state_change_after_trigger AFTER UPDATE OF state ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_state_change_after()
    import_job_state_change_before_trigger BEFORE UPDATE OF state ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_state_change_before()
    import_job_strategy_fixed BEFORE UPDATE OF strategy ON import_job FOR EACH ROW EXECUTE FUNCTION admin.import_job_strategy_fixed()
Access method: heap

```
