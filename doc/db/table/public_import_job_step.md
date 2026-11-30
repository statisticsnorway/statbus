```sql
                                                                                                                   Table "public.import_job_step"
 Column  |  Type   | Collation | Nullable | Default | Storage  | Compression | Stats target |                                                                              Description                                                                               
---------+---------+-----------+----------+---------+----------+-------------+--------------+------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 job_id  | integer |           | not null |         | plain    |             |              | The import job.
 step_id | integer |           | not null |         | plain    |             |              | An import step of the job's definition (its snapshot's import_step_list).
 runs    | boolean |           | not null |         | plain    |             |              | Whether the job runs the step.
 reason  | text    |           | not null |         | extended |             |              | Why the step runs or not, in plain words shown to the person: the step's import_step.runs_reason, the file columns it reads, or that the file has none of its columns.
Indexes:
    "import_job_step_pkey" PRIMARY KEY, btree (job_id, step_id)
Check constraints:
    "import_job_step_reason_check" CHECK (reason <> ''::text)
Foreign-key constraints:
    "import_job_step_job_id_fkey" FOREIGN KEY (job_id) REFERENCES import_job(id) ON DELETE CASCADE
    "import_job_step_step_id_fkey" FOREIGN KEY (step_id) REFERENCES import_step(id) ON DELETE CASCADE
Policies:
    POLICY "import_job_step_authenticated_select_all" FOR SELECT
      TO authenticated
      USING (true)
Not-null constraints:
    "import_job_step_job_id_not_null" NOT NULL "job_id"
    "import_job_step_step_id_not_null" NOT NULL "step_id"
    "import_job_step_runs_not_null" NOT NULL "runs"
    "import_job_step_reason_not_null" NOT NULL "reason"
Access method: heap

```

**Comment:** Each import step of a job, whether it runs for the job's file, and why. Filled when the job states its header (admin.import_job_state_file_columns), from import_step.runs and the file's used columns (public.import_job_column); the analysis and processing phases run only the steps that run (import.job_steps_that_run), so a file of a few columns is not analysed for the columns it lacks.
