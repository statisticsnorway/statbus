```sql
                                                                                                     Table "public.import_job_column"
   Column    |         Type          | Collation | Nullable | Default | Storage  | Compression | Stats target |                                                        Description                                                        
-------------+-----------------------+-----------+----------+---------+----------+-------------+--------------+---------------------------------------------------------------------------------------------------------------------------
 job_id      | integer               |           | not null |         | plain    |             |              | The import job whose file has this column.
 ordinal     | integer               |           | not null |         | plain    |             |              | The column's place in the file's header, from 1.
 column_name | text                  |           | not null |         | extended |             |              | The header name, trimmed, as the upload table names the column.
 use         | import_job_column_use |           | not null |         | plain    |             |              | What the job does with the column (public.import_job_column_use).
 data_column | text                  |           |          |         | extended |             |              | For a used column: the data table column it fills, from the definition's mapping.
 reason      | text                  |           |          |         | extended |             |              | For an unknown or filled_by_job column: why the job does not read it, when the cause is known; shown to the person as is.
Indexes:
    "import_job_column_pkey" PRIMARY KEY, btree (job_id, ordinal)
    "import_job_column_job_id_column_name_key" UNIQUE CONSTRAINT, btree (job_id, column_name)
Check constraints:
    "data_column_when_used" CHECK ((use = 'used'::import_job_column_use) = (data_column IS NOT NULL))
    "import_job_column_column_name_check" CHECK (column_name <> ''::text)
    "import_job_column_ordinal_check" CHECK (ordinal >= 1)
    "reason_when_not_read" CHECK (reason IS NULL OR (use = ANY (ARRAY['unknown'::import_job_column_use, 'filled_by_job'::import_job_column_use])))
Foreign-key constraints:
    "import_job_column_job_id_fkey" FOREIGN KEY (job_id) REFERENCES import_job(id) ON DELETE CASCADE
Policies:
    POLICY "import_job_column_authenticated_select_all" FOR SELECT
      TO authenticated
      USING (true)
Not-null constraints:
    "import_job_column_job_id_not_null" NOT NULL "job_id"
    "import_job_column_ordinal_not_null" NOT NULL "ordinal"
    "import_job_column_column_name_not_null" NOT NULL "column_name"
    "import_job_column_use_not_null" NOT NULL "use"
Access method: heap

```

**Comment:** The columns of an import job's file, each once, with what the job does with it (dbmsxy). Written when the upload states the file's header, before any row is read, by admin.import_job_state_file_columns (through public.import_job_accept_upload_columns); never edited afterwards. It is the job's own column plan: the upload table holds every listed column as uploaded, the data table holds the data columns of the used ones (admin.import_job_prepare), and processing writes only values they give (import.listed_raw_columns). The upload page and the job's data view read it to show what happens to each column.
