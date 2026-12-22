# Review of 6xfw8b: identifier clashes, part by part

The site runs at https://d.localhost:3071 with the small demo data, on branch `6xfw8b-rebase` at ba00de85a.
Two failed imports were made for this review. Each has 6 rows: 2 identifier mismatches, 2 identifier conflicts, 1 bad date and 1 good row.
Job 5 (`legal_units_2026`) is the one walked in these pictures, so it has changed since shot 01. Job 6 (`try_it_legal_units_2026`) still has its errors, for you to try.
The downloaded and filled-in CSV files are in `files/`. The Excel file cannot be attached to a ticket, so it is only at `~/ssb/statbus_d/tmp/6xfw8b/shots-review-1/files/legal_units_2026-identifier-mismatch.xlsx`. What is broken or confusing is listed at the end.

## Part A: download the rows that failed

A person opens a failed job and downloads only the kind of rows they want to work on.
Open: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data

### 01-failed-job-page
Job 5 right after it failed. The red box says which date is wrong and that nothing was imported. Rows 1 and 2 are mismatches, 3 and 4 conflicts, 5 the bad date, 6 is fine.

### 02-download-menu
The Download button gives one choice per kind of row, with its count, as CSV or Excel.

### 03-palette-download
The same choices from the command palette, and the message after a download.

### 04-download-menu-after-fixes
The same menu on job 5 after parts C to E. The counts follow the registry as it is now: 1 mismatch is left, no conflicts, and 4 rows are under Other errors. See finding 7.

## Part B: the mismatch file

A person opens the downloaded file and writes the right value on each line.
Open: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data and choose Download, Identifier mismatch, Excel.

### 05-mismatch-file
The Data sheet, one line per failed row, with the stored value, the file's value, and empty columns for the right value and a note. This picture is the sheet's content drawn as a web table, not Excel itself.

### 06-mismatch-what-now-sheet
The What now sheet in the same file, which explains how to fill it in. Also drawn as a web table, not Excel itself.

## Part C: upload the corrections

A person creates a correction job and uploads the filled-in file.
Open: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data, open the palette (Cmd Shift K) and choose Create job to correct identifiers.

### 07-palette-create
The palette choice that creates the correction job.

### 08-correction-upload-page
The upload page, with instructions and the job it was made for. See finding 1.

### 09-correction-file-chosen
The filled file is chosen. The page lists the columns it uses, the choice for empty values, and a preview. See finding 5.

### 10-line-left-empty
Another correction job, with one line left empty. That line is not decided and changes nothing. See finding 5.

## Part D: apply the corrections

A person applies the corrections, and the rows that failed on an identifier run again in a new job.
Open: https://d.localhost:3071/import/jobs/import_job_7/data

### 11-correction-job-panel
The finished correction job says what changed in the registry and offers Apply corrections or Not now.

### 12-not-now-palette
After Not now the panel stays away, also after a reload. The palette still offers Apply corrections.

### 13-applied-job
The new job, job 8. Rows 1 and 2 went in. Rows 3 and 4 are conflicts, which the correction file does not cover, so they fail again.

### 14-correction-job-after
The correction job afterwards, with a link to the job it was applied in.

### 15-jobs-list
The jobs list, taken before jobs 9 and 10 were made. Job 8 says it comes from job 5, and job 7 is grey and says it was applied.

### 16-pick-a-job-list
A correction job that was not made for a particular job asks which job to apply to. Here the list is empty. See finding 4.

### 17-right-after-apply
Job 7 applied once more, after the conflicts were fixed in part E. All 4 rows went in. The page has not been reloaded. See finding 6.

## Part E: fix an identifier on the unit's own page

A person changes, removes or adds an identifier on the unit page, with a note on why if they want.
Open: https://d.localhost:3071/legal-units/20 and https://d.localhost:3071/legal-units/21

### 18-unit-edit-with-note
Changing the tax_ident of EQUATOR GLOBE SOLUTIONS. A note field appears, showing the old and the new value.

### 19-value-on-another-unit
The save is refused, and the message names the unit that has the value. See finding 2.

### 20-remove-value-confirm
Removing the value from the other unit asks for confirmation first.

### 21-saved-note-on-unit
Saved. The unit's notes have the old value, the new value, the reason, who and when.

### 22-saved-without-note
The other unit, saved without a written note. Its notes still say what was removed and added, and by whom.

### 23-no-clone-identifier-error-rows
Back on job 8 after the conflicts were fixed. The palette has no Clone identifier error rows. See finding 3.

## Part F: What now?

A person opens an error, clicks What now?, and gets steps and links to the units.
Open: https://d.localhost:3071/import/jobs/try_it_legal_units_2026/data and click an error on row 1 or 3.

### 24-what-now-mismatch
The steps for a mismatch: when the file is wrong, when the stored value is wrong, and when there are many rows.

### 25-unit-new-tab
The unit link opens the unit in a new tab.

### 26-what-now-conflict
The steps for a conflict, with links to both units.

### 27-firefox-new-tab
A unit link opened from job 6 in Firefox. The unit page loads without "Something went wrong".

## Findings

None of these were fixed.

1. **Wrong text about dates (08).** The correction upload page says the import requires valid_from and valid_to columns. A correction file has neither, and the upload works without them. The same text is on master, but it is wrong for this kind of job.
2. **The note is lost when a save is refused (18, 19).** The new value stays in its field, but the typed note is emptied and has to be written again.
3. **The step that What now? asks for disappears (23, 26).** What now? says to fix the units and then choose Clone identifier error rows. Once the units are fixed that choice is gone, though rows 3 and 4 of job 8 still stand as errors. The palette shows it only while the job has mismatches or conflicts against the registry as it is now, and fixing the units brings that to 0. Clone settings and upload is still there, and runs all the rows again.
4. **A failed job cannot be picked (16).** The list only looks at finished jobs. Job 6 has 2 mismatches but its state is failed, so the list says "No results found" and does not say why.
5. **An empty line is described in different ways (09, 10).** The page says both that a line left empty changes nothing and that an empty new value is an error to fix. In the job, the line has state error, while the counter says "2 ok".
6. **Details missing right after Apply (17).** On the page Apply opens, Definition shows a dash and "job 5" is not a link, still so after 15 seconds. Job 8, opened directly (23), shows both.
7. **The menu and the table disagree (04).** After the fixes, the Download menu on job 5 counts 1 mismatch and no conflicts, while the table still shows 2 mismatches and 2 conflicts. The menu follows the registry as it is now, and the table shows the errors from when the job ran. Rows 1, 3 and 4 are therefore downloaded under Other errors.
