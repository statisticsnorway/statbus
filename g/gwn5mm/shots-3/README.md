# gwn5mm: a processing failure stored once on the job (check 7)

Branch feat/gwn5mm-hold-dependents, slot a, viewport 1440x1000. Job 44 (tmp/gwn5mm/procfail.sql): 12 legal
units, processing batch size 4, so 3 batches. A temporary trigger refused the contacts of batch 2 (rows 5-8);
it was dropped after the job failed. Batch 1 (rows 1-4) stayed imported, batch 2 was undone and batch 3 never
ran. The failure is stored only on the job, as import_job.error:

    {"processing_failed": {"step": "contact", "batch_seq": 2, "batch_count": 3, "first_row_id": 5,
      "last_row_id": 8, "imported_rows": 4, "message": "Contact refused (...)", "sqlstate": "P0001",
      "detail": null, "context": "PL/pgSQL function ... (the database's call stack)"}}

The rows get no copy: rows 5-12 are 'processing' with no errors, and the page marks rows 5-8 from the job.

| File | What to look at | URL |
|------|-----------------|-----|
| 01-processing-stopped-message.png | The red message: batch 2 of 3 (rows 5-8), contact step, rows 1-4 imported, rows 5-12 not, a StatBus fault to report. Row Id 5-8 carry a red mark | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_procfail/data |
| 02-details-opened.png | Details opened: step, batch, rows in the batch, rows imported before it, database message, SQLSTATE, context, and Copy details (copies the stored jsonb) | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_procfail/data |
| 03-row-mark-clicked.png | Row 5's red mark clicked: the same message, read from the job | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_procfail/data |
