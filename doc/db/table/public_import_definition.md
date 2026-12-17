```sql
                                                                                                                                                                                                             Table "public.import_definition"
          Column          |           Type           | Collation | Nullable |                                      Default                                      | Storage  | Compression | Stats target |                                                                                                                   Description                                                                                                                   
--------------------------+--------------------------+-----------+----------+-----------------------------------------------------------------------------------+----------+-------------+--------------+-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 id                       | integer                  |           | not null | generated always as identity                                                      | plain    |             |              | 
 slug                     | text                     |           | not null |                                                                                   | extended |             |              | 
 name                     | text                     |           | not null |                                                                                   | extended |             |              | 
 note                     | text                     |           |          |                                                                                   | extended |             |              | 
 data_source_id           | integer                  |           |          |                                                                                   | plain    |             |              | 
 strategy                 | import_strategy          |           | not null | 'insert_or_update'::import_strategy                                               | plain    |             |              | Which units a job of this definition may touch (insert_only, update_only, insert_or_update), when the job states none (import_job.strategy).
 mode                     | import_mode              |           | not null |                                                                                   | plain    |             |              | Defines the structural mode of the import, e.g., if an establishment is linked to a legal unit (formal) or directly to an enterprise (informal).
 valid_time_from          | import_valid_time_from   |           | not null |                                                                                   | plain    |             |              | Declaratively defines how the validity period for imported records is determined (from a job-level time context or from columns in the source file).
 user_id                  | integer                  |           |          |                                                                                   | plain    |             |              | 
 enabled                  | boolean                  |           | not null | true                                                                              | plain    |             |              | 
 custom                   | boolean                  |           | not null | true                                                                              | plain    |             |              | 
 valid                    | boolean                  |           | not null | false                                                                             | plain    |             |              | Indicates if the definition passes validation checks.
 validation_error         | text                     |           |          |                                                                                   | extended |             |              | Stores validation error messages if not valid.
 default_retention_period | interval                 |           | not null | '1 year 6 mons'::interval                                                         | plain    |             |              | Default period after which related job data (job record, _upload, _data tables) can be cleaned up. Calculated from job creation time.
 import_as_null           | text[]                   |           | not null | ARRAY[''::text, 'NA'::text, 'N/A'::text, 'NULL'::text, 'NONE'::text, 'NaN'::text] | extended |             |              | Array of text values to treat as NULL during import. Matching is case-insensitive. Default includes empty string, NA, N/A, NULL, and NONE.
 created_at               | timestamp with time zone |           | not null | now()                                                                             | plain    |             |              | 
 updated_at               | timestamp with time zone |           | not null | now()                                                                             | plain    |             |              | 
 unique_units             | boolean                  |           | not null | true                                                                              | plain    |             |              | 
 empty_cells              | import_empty_cells       |           | not null | 'patch'::import_empty_cells                                                       | plain    |             |              | What an empty cell does to a stored value of an existing unit in a job of this definition, unless the job states its own (import_job.empty_cells); see the type public.import_empty_cells. Default patch: an empty cell keeps the stored value.
 date_format              | import_date_format       |           | not null | 'YYYY-MM-DD'::import_date_format                                                  | plain    |             |              | The form of every date cell in a job of this definition, unless the job states its own (import_job.date_format); see the type public.import_date_format. Default YYYY-MM-DD.
Indexes:
    "import_definition_pkey" PRIMARY KEY, btree (id)
    "import_definition_name_key" UNIQUE CONSTRAINT, btree (name)
    "import_definition_slug_key" UNIQUE CONSTRAINT, btree (slug)
    "ix_import_data_source_id" btree (data_source_id)
    "ix_import_definition_enabled" btree (enabled)
    "ix_import_user_id" btree (user_id)
Check constraints:
    "valid_time_unique_units_matrix" CHECK (NOT (valid_time_from = 'job_provided'::import_valid_time_from AND unique_units = false))
Foreign-key constraints:
    "import_definition_data_source_id_fkey" FOREIGN KEY (data_source_id) REFERENCES data_source(id) ON DELETE RESTRICT
    "import_definition_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth."user"(id) ON DELETE SET NULL
Referenced by:
    TABLE "import_definition_step" CONSTRAINT "import_definition_step_definition_id_fkey" FOREIGN KEY (definition_id) REFERENCES import_definition(id) ON DELETE CASCADE
    TABLE "import_job" CONSTRAINT "import_job_definition_id_fkey" FOREIGN KEY (definition_id) REFERENCES import_definition(id) ON DELETE CASCADE
    TABLE "import_mapping" CONSTRAINT "import_mapping_definition_id_fkey" FOREIGN KEY (definition_id) REFERENCES import_definition(id) ON DELETE CASCADE
    TABLE "import_source_column" CONSTRAINT "import_source_column_definition_id_fkey" FOREIGN KEY (definition_id) REFERENCES import_definition(id) ON DELETE CASCADE
Policies:
    POLICY "import_definition_admin_user_manage"
      TO admin_user
      USING (true)
      WITH CHECK (true)
    POLICY "import_definition_authenticated_read" FOR SELECT
      TO authenticated
      USING (true)
    POLICY "import_definition_regular_user_read" FOR SELECT
      TO regular_user
      USING (true)
Not-null constraints:
    "import_definition_id_not_null" NOT NULL "id"
    "import_definition_slug_not_null" NOT NULL "slug"
    "import_definition_name_not_null" NOT NULL "name"
    "import_definition_strategy_not_null" NOT NULL "strategy"
    "import_definition_mode_not_null" NOT NULL "mode"
    "import_definition_valid_time_from_not_null" NOT NULL "valid_time_from"
    "import_definition_enabled_not_null" NOT NULL "enabled"
    "import_definition_custom_not_null" NOT NULL "custom"
    "import_definition_valid_not_null" NOT NULL "valid"
    "import_definition_default_retention_period_not_null" NOT NULL "default_retention_period"
    "import_definition_import_as_null_not_null" NOT NULL "import_as_null"
    "import_definition_created_at_not_null" NOT NULL "created_at"
    "import_definition_updated_at_not_null" NOT NULL "updated_at"
    "import_definition_unique_units_not_null" NOT NULL "unique_units"
    "import_definition_empty_cells_not_null" NOT NULL "empty_cells"
    "import_definition_date_format_not_null" NOT NULL "date_format"
Triggers:
    shipped_row_guard BEFORE INSERT OR DELETE OR UPDATE ON import_definition FOR EACH ROW EXECUTE FUNCTION admin.shipped_row_guard('valid', 'validation_error')
    trg_validate_import_definition_after_change AFTER INSERT OR DELETE OR UPDATE OF slug, data_source_id, strategy, mode, valid_time_from, default_retention_period, unique_units ON import_definition FOR EACH ROW EXECUTE FUNCTION admin.trigger_validate_import_definition()
Access method: heap

```
