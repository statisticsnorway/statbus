# gwn5mm: Approve OK rows holds back the rows that depend on a held-back founding row

Unit A: row 1 (its founding row) has a warning (no region), rows 2-3 are later years of A. Unit B: row 4, OK.
01-02 are from master's code, 03-04 from branch feat/gwn5mm-hold-dependents. Viewport 1440x1000.

| File | What to look at | URL |
|------|-----------------|-----|
| 01-before-review.png | master: "Approve OK rows (3)" counts rows 2-3 of unit A, though they depend on row 1 | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_repro/data |
| 02-before-failed.png | master, after Approve OK rows: the whole job fails (enterprise_id null), every row carries the error, nothing imported | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_repro/data |
| 03-after-review.png | branch: rows 2-3 warn "Depends on row 1, which has a warning; held back with it when only OK rows are approved"; "Approve OK rows (1)" | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_fixed/data |
| 04-after-finished.png | branch, after Approve OK rows: job finished, rows 1-3 held back (3 held back), row 4 imported | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_fixed/data |
| 05-dev-file-replay.md | Text, not a screenshot (slot a holds Norway's setup; the dev file needs dev's demo setup): counts per run of dev job 24's file: master fails twice and leaves 22 enterprises and 2 locations without a unit; the migration removes them; the branch finishes (OK rows: 66 imported, 3 held back, 7 errors; OK and warning rows: 69) | - |
| 06-failed-batch-nothing-imported.png | branch: the contact step fails the batch (a temporary trigger refused contacts, since dropped). The job reads Failed with the step's message; each row carries it; 0 imported, no legal unit written. Note: the "3 ok" chip counts these rows though they are in error. | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_failbatch/data |
