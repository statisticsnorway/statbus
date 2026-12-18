# tvmtk4 screenshots

Branch `feat/tvmtk4-failed-job-plain` at **af30aef3d** (slot d, 2026-12-17). Script: `tmp/tvmtk4/shots.mjs`; input files: `tmp/tvmtk4/files/`.
Jobs: 24 ISO file, 25 day-first file with DD.MM.YYYY, 26 day-first file with the default YYYY-MM-DD (fails), 27 2010-02-31 (fails).

| File | What to look at | URL |
|---|---|---|
| 01-upload-simple-dates-line.png | Simple (1440x1000): one plain line, "Dates are written year-month-day, like 2010-08-17." No pointer to Advanced | https://d.localhost:3071/import/legal-units/upload/import_job_28 |
| 02-upload-advanced-date-format-list.png | Advanced: the list of four formats (drawn open) | https://d.localhost:3071/import/legal-units/upload/import_job_24 |
| 03-upload-opens-in-advanced-when-job-format-differs.png | Job format differs from the definition's, so the page opens in Advanced | https://d.localhost:3071/import/legal-units/upload/import_job_25 |
| 04-day-first-job-data-page-header-dates-and-steps.png | Header: "Dates day.month.year ...", "Steps N run, M not run (i)" | https://d.localhost:3071/import/jobs/import_job_25/data |
| 05-jobs-list-failed-job-nothing-imported.png | Failed job 26: Processed says "Nothing imported" | https://d.localhost:3071/import/jobs |
| 06-failed-job-message-wrong-form-points-to-advanced.png | Message: wrong form, why nothing is imported, switch to Advanced | https://d.localhost:3071/import/jobs |
| 07-failed-job-data-page-not-imported-and-row-errors.png | Chip "1 not imported" (not "ok"), row errors | https://d.localhost:3071/import/jobs/import_job_26/data |
| 08-data-page-steps-info-opened.png | Steps (i) opened: steps not run and why | https://d.localhost:3071/import/jobs/import_job_26/data |
| 09-not-a-real-day-message.png | "2010-02-31 is not a real day", advice to correct the file | https://d.localhost:3071/import/jobs |
| 10-not-a-real-day-data-page.png | Same job's data page | https://d.localhost:3071/import/jobs/import_job_27/data |
| 11-failed-job-before-download.png | Failed job 26 before download | https://d.localhost:3071/import/jobs/import_job_26/data |
| 12b-import_job_26-errors.xlsx | Errors download (Excel): plain text under the file's column names | https://d.localhost:3071/api/import/download?slug=import_job_26&filter=error&format=xlsx |
| 12c-import_job_26-errors.csv | Errors download (CSV): "birth_date: 01.02.1999 is not a date in the form YYYY-MM-DD" | https://d.localhost:3071/api/import/download?slug=import_job_26&filter=error&format=csv |
| 13-jobs-list-all-jobs.png | All jobs | https://d.localhost:3071/import/jobs |
