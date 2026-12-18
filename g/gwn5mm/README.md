# gwn5mm: founding-row texts, short (checks 4 and 5)

Branch feat/gwn5mm-hold-dependents, slot a, viewport 1440x1000. Job 29 (short.sql): unit A's founding row 1
warns (no region), rows 2-3 are later years; unit B OK. Job 30 (errprop.sql): unit A's founding row 1 has no
name, rows 2-3 later years; unit B's rows 4-5 have no name, row 6 later; unit C OK.
founding_row_id is visible by default (right of the first screen); shots 02 and 04 scroll to it.

| File | What to look at | URL |
|------|-----------------|-----|
| 01-review-warnings.png | Warnings column, rows 2-3: "Warning propagated from founding row 1"; Approve OK rows (1) | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_short/data |
| 02-founding-row-id-warning.png | Founding Row Id column: rows 2-3's cell "1" marked amber | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_short/data |
| 03-review-errors.png | Errors column: rows 2-3 "Error propagated from row 1", row 6 "Error propagated from rows 4, 5"; found in analysis, job in review | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_errprop/data |
| 04-founding-row-id-error.png | Founding Row Id column: rows 2, 3 and 6 marked red with the error icon | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_errprop/data |
| 05-founding-row-id-warning-icon.png | Founding Row Id column, rows 2-3: cell "1" with the amber triangle (after the fix, 4dab98ec) | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_short/data |
| 06-founding-row-id-warning-opened.png | Row 2's amber triangle clicked: "Warning propagated from founding row 1" | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_short/data |
| 07-founding-row-id-error-opened.png | Row 2's red triangle clicked: "Error propagated from row 1" (job recreated from errprop.sql as job 40) | https://a.statbus.org:3041/import/jobs/import_job_gwn5mm_errprop/data |

Job 29 was then approved for its OK rows: finished, 1 imported, 3 held back.
