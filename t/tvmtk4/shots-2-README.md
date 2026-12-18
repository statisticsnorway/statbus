# tvmtk4 shots-2 (checks 8, 9, 10, 11), 1440 wide, commit d82aa987f

| File | Shows | Page |
|------|-------|------|
| 01-jobs-list-failed-job-analysis-and-processed.png | Job 37 (mixed.csv: a day-first birth_date, a missing name, an unknown sector, one fine row) failed after a full analysis: Analysis "1 not imported 1 warn 2 err", Processed a red bar and 0. Jobs 22, 26, 27 failed before analysis under the old code, so their Analysis bar is at 0% | https://d.localhost:3071/import/jobs |
| 02-failed-job-message-opened.png | The message in three lines: the issue, why nothing was imported, the remedies | https://d.localhost:3071/import/jobs (error dialog of job 37) |
| 03-not-a-real-day-message.png | 2010-02-31: "1 date in birth_date is not a real day: row 1 has 2010-02-31." / "Nothing was imported." / "Correct it in your file and import again." | https://d.localhost:3071/import/jobs (error dialog of job 38) |
| 04-failed-job-data-page-all-row-errors.png | Job 37's data page: the message in lines, and every row's problem: the date error, the missing name, and the XXXX sector warning | https://d.localhost:3071/import/jobs/import_job_37/data |
