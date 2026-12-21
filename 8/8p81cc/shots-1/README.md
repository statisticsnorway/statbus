# 8p81cc shots-1: Unit Update imports location, coordinates and contact

Slot b at master be8bd1731, 1440x1000, signed in as an admin. One legal unit (tax_ident 485000001) and one establishment (485000011) were loaded with an address and a web address, as test 485 does. Then a Unit Update (Job Provided Time) job received `unit-update-8p81cc.csv` (tax_ident, latitude, longitude, email_address, phone_number) through the upload page. It analysed and processed both rows, and each row updated the unit its identifier found.

Gaps found:
- The import UI has no entry for Unit Update: no left-menu step, no page to start such a job, and the jobs list does not link a Unit Update job to an upload page. The job here was created in SQL, then the file was uploaded in the UI at `/import/upload/<slug>`.
- There are no sample files for Unit Update: no CSV in `app/public/demo` and no Excel demo or template link. The owner asked for the CSV and Excel samples, but there are none to download, so none are attached. The data file used here is attached instead.
- The upload page lists no columns, and it wrongly says the import requires valid_from and valid_to columns, though this is the Job Provided Time definition.
- Each row carries a warning on data source `nlr` even though that code exists. The setup legal unit and establishment jobs show the same warning, so it is not specific to Unit Update.

## 01 Import page
The full-width import page with the left "Import steps" menu. Unit Update is not listed.

## 02 Left menu
A close-up of the left menu. It has Legal Units, Establishments, Establishments Without Legal Units, View Jobs, Analyze Data and Summary. There are no Unit Update entries.

## 03 Unit Update upload page
The generic upload page for job "Unit Update review 8p81cc" (definition Unit Update (Job Provided Time)), before the file is chosen. It shows no column list and the misleading valid_from/valid_to note.

## 04 Jobs list
Job 24, Unit Update, is Finished with 2 of 2 rows processed. Jobs 22 and 23 loaded the two units.

## 05 Unit Update job data
Both rows have operation update, state processed, and merge status contact APPLIED and physical_location APPLIED. Row 1 is tax_ident 485000001 (legal unit) and row 2 is 485000011 (establishment).

## 06 Legal unit Identification, before
Physical location Storgata 1. Latitude and longitude are not set.

## 07 Legal unit Contact, before
Web address one.no. Email and phone are empty.

## 08 Legal unit Identification, after
Latitude 59.911491 and longitude 10.757933, with the map pin in Oslo. The address is unchanged.

## 09 Legal unit Contact, after
Email one@example.no and phone 22000001. The web address one.no is kept.

## 10 Establishment Identification, before
Physical location Lillegata 1. Coordinates are not set.

## 11 Establishment Contact, before
Web address est-one.no. Email and phone are empty.

## 12 Establishment Identification, after
Latitude 63.430515 and longitude 10.395053, with the map pin in Trondheim. The address is unchanged.

## 13 Establishment Contact, after
Email est-one@example.no and phone 22000011. The web address est-one.no is kept.
