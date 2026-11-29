# afs5jm sketch: Customize columns in Download (your choice B, 2026-11-23)

**Nothing is built yet.** This is the design for you to correct first, and it can become a local prototype on a review branch.

## Where it sits
The Download menu on /search keeps **All columns** first, which is today's file and the default. Under it:

- **Presets:** one click each, then the format (CSV or Excel).
- **Customize columns…:** opens a dialog.

## Presets (from today's export columns, in export order)

| Preset | Columns |
|---|---|
| All columns | Today's file. |
| Identification | The identifiers (e.g. tax_ident), name, unit_type, valid_from, valid_to. |
| Address | Identification, plus the physical and postal address, region and country. |
| Contact | Identification, plus web, e-mail and the phone numbers. |
| Classification | Identification, plus activity codes and names, sector, legal form, status and size. |
| Statistics | Identification, plus every statistical variable (e.g. employees, turnover). |

## Customize columns dialog

- The columns are shown in **groups**, one tick box per group, with each group opening to show its columns:
  - Identifiers; Dates and name; Activity; Sector and legal form; Physical address; Coordinates; Postal address; Contact; Status and size; Statistics.
- It starts from the preset last used, or All. Buttons **All** and **None** are at the top.
- The file keeps **export order**, whatever order the boxes were ticked in.
- Identifiers and name stay ticked unless unticked on purpose, so a file can always be matched back to units.
- The choice is remembered on this browser for the next download (local storage), not on the server.

## How it works underneath (not user-facing)

- The Download request carries the chosen column names (`columns=tax_ident,name,...`).
- `exportColumns` keeps its single ordered list and **filters** it to the names asked for. A name not in the list is refused.
  - So order, rows and count stay exactly those of the full download.
- The tests are the ones check 2 names: the header and row count for CSV and Excel against the full download of the same filter.

## Questions for you, one at a time
1. Are these presets the right ones, and should a preset download at once, or open the dialog pre-ticked?
