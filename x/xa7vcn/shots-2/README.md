# xa7vcn check 6: clickable warning icon on a missing-region cell (slot a)

Server: https://a.statbus.org:3041 (slot a dev server), commit afd2491e (branch feat/07z9tt-exemptions = master incl. gwn5mm, plus identifier-rule changes not touching the import data page; footer shows "commit afd2491e").
Job: 120, https://a.statbus.org:3041/import/jobs/import_job_120/data (rejected and deleted after the shots).
File: a-missing-region-check.csv = dev-missing-region-check.csv adjusted for slot a's Norway data: legal unit 140000001 (instead of 2200019), country NO (instead of UN), row 2 region 0301 (Oslo, instead of 1). Row 1's region stays empty. Imported as Establishments for LU (Job Provided Time), Live frame 2026. Slot a has no active tax_ident or stat_ident rule.
Row Id 1 = "Without Region check", Row Id 2 = "With Region check". Viewport 1440x1000.

- 01-missing-region-cell-icon.png: row 1's Physical Region cell is marked amber and holds the amber triangle icon (button "Warning for Physical Region").
- 02-icon-clicked-message.png: the icon clicked; its popover opens under the cell with the message "missing".
- 03-other-row-no-icon.png: row 2's Physical Region cell shows 0301 (region id 17) with no icon and no mark (row 1's icon keeps a focus ring after the popover was closed).
