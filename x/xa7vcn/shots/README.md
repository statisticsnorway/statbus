# xa7vcn on dev (v2026.12.2-rc.05), job 29

Live link: https://dev.statbus.org/import/jobs/import_job_29/data
File: dev-missing-region-check.csv (unchanged), imported via Import > Upload Establishments
(definition "Establishments for LU (Job Provided Time)", Live frame 2026, default review mode).
The job is analysed and waiting for review (left as is).

| Shot | What to look at |
|------|-----------------|
| 01-data-page-row-warning.png | Row 1 "Without Region check": Warnings cell shows "missing"; row 2 "With Region check" shows "-". |
| 01b-data-page-region-cell-marked.png | Same page scrolled right: row 1's Physical Region cell is marked amber (title "physical_region_code: missing"); row 2's cell (1 / Europe) is not. |
| 02-warning-expanded.png | Row 1's warning clicked open: "1 issue", physical_region_code, missing. |
| 03-excel-download-warnings.png | import_job_29-warnings.xlsx (the page's download > Excel) rendered as a table: one row, row_id 1, warnings {"physical_region_code_raw": null}. The file is in tmp/xa7vcn/download-import_job_29-warnings.xlsx. |
