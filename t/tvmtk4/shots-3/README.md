# tvmtk4 shots-3 (check 12), 1440 wide

Job 45 is mixed.csv (a day-first birth_date, a missing name, an XXXX sector, one fine row), uploaded on this branch.

| File | Shows | Page |
|------|-------|------|
| 01-jobs-list-failed-job-analysis-ok.png | Failed job 45's Analysis reads "1 ok 1 warn 2 err" in green/yellow/red, like finished job 25's "3 ok"; Processed alone shows what was imported: the red 0. Jobs 32-38 (older runs) read the same, since the counts come from the job | https://d.localhost:3071/import/jobs |
| 02-failed-job-data-page-ok-chip-and-row-states.png | Job 45's data page: chip "1 ok" in green; rows 3 and 4 (no errors) are state analysed, not analysing: analysis ended like any job's, then the job failed | https://d.localhost:3071/import/jobs/import_job_45/data |
