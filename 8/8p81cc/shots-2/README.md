# 8p81cc shots-2: Unit Update and Update-only imports from the command palette

Slot b, branch feat/8p81cc-unit-update-ui at 276b5249e, 1440x1000, full width, signed in as an admin. Everything is reached from the command palette (Menu, top right). The left "Import steps" menu is unchanged. A Unit Update job (Job Provided Time) updated legal unit SANDNES ELEKTRISKE AS (tax_ident 810034882) and establishment Review Establishment 8p81cc (485000011) from `unit-update-shots-2.csv`. A Legal Units job started with "Update legal units" (Update only) gave SERVI GROUP AS (810324562) coordinates from `update-only-legal-units-shots-2.csv`. Sample files: `unit_updates_demo.csv` and `unit_updates_with_source_dates_demo.csv`.

## 01 Palette items
Typing "Update" in the palette shows Update Units, Update legal units and Update establishments. The left menu behind it is unchanged.

## 02 Unit Update start page
The Update Units page, opened from the palette. You choose the time frame (Job Provided Time) or Source Dates, then continue to upload.

## 03 Upload page with its column list
The job's upload page lists the columns of its definition: identifiers, physical and postal location with coordinates, contact and data source. There is no valid_from/valid_to note, because this is the Job Provided Time definition (the e2e spec checks that the Source Dates definition shows it).

## 04 The sample CSV opened
`/demo/unit_updates_demo.csv`: tax_ident, latitude, longitude, email_address, phone_number. The Source Dates sample adds valid_from and valid_to.

## 05 Legal unit Identification, before
SANDNES ELEKTRISKE AS before the update.

## 06 Legal unit Contact, before
Email and phone are empty.

## 07 Establishment Identification, before
Review Establishment 8p81cc before the update.

## 08 Establishment Contact, before
Email est-one@example.no, phone 22000011, web est-one.no.

## 09 File chosen
The Unit Update file is chosen. The file changes only tax_ident, latitude, longitude, email_address and phone_number.

## 10 Jobs list
Job 38, Unit Update (Job Provided Time), is Finished. Its row links to /import/unit-updates/upload/import_job_38. Job 35 failed because its first file named an establishment whose validity starts after the job's time frame begins. That is a data error, not a UI one, so job 38 was run with another establishment.

## 11 Unit Update job data
Both rows have operation update and state processed. The merge status is contact APPLIED and physical_location APPLIED.

## 12 Legal unit Identification, after
Latitude 58.852100 and longitude 5.735200. The address is unchanged.

## 13 Legal unit Contact, after
Email post@sandnes-elektriske.example and phone 51000001.

## 14 Establishment Identification, after
Latitude 63.446800 and longitude 10.421700.

## 15 Establishment Contact, after
Email post@review-establishment.example and phone 73000011. The web address est-one.no is kept.

## 16 Update establishments: Advanced, Update only
Palette "Update establishments" opens Upload Establishments. After a file is chosen, Advanced is selected and "Update only" is checked.

## 17 Update-only legal unit, before
SERVI GROUP AS, Rasmus Solbergs vei 1. Latitude and longitude are not set.

## 18 Update legal units: Advanced, Update only
Palette "Update legal units" opens Upload Legal Units with Advanced selected and "Update only" checked. The file has only tax_ident, latitude and longitude.

## 19 Update-only job data
Job 37 has one row, with operation update and state processed. legal_unit and physical_location are APPLIED.

## 20 Update-only legal unit, after
Latitude 59.437600 and longitude 10.666100. The name and address are unchanged.
