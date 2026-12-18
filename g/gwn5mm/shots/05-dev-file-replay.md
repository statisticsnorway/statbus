# 05: replay of dev job 24's file (dates made ISO)

76 rows, legal_unit_source_dates, review if warnings or errors. Each run uses a fresh database from the
test template with dev's demo setup (ISIC v4, country UN, demo regions). Analysis is the same in every
run: 7 row errors (rows 58-61: duplicate tax_ident 2212760166; row 74: region for a non-domestic country;
rows 75-76: skipped with row 74) and 1 warning (row 1: unknown region 22562; it is the founding row of
rows 2-3).

| Run | Approved | Job | Imported | Held back | Row errors | Legal units | Unitless enterprises / locations |
|-----|----------|-----|----------|-----------|------------|-------------|----------------------------------|
| master, 1st job | OK rows (68) | failed: contact check "One and only one statistical unit id must be set" (= dev 24) | 0 | 1 | 68 use rows + 7 | 0 | 22 / 2 |
| master, same file again | OK rows (68) | failed: exclusion constraint location_type_establishment_id_valid (= dev 25-26) | 0 | 1 | 68 use rows + 7 | 0 | 22 / 2 |
| that database after both branch migrations | - | - | - | - | - | 0 | 0 / 0 (constraint "location belongs to one unit" in place) |
| that database, same file again | OK rows | finished | 66 | 3 (rows 1-3) | 7 | 24 | 0 / 0 |
| branch, fresh | OK rows (66) | finished | 66 | 3 (rows 1-3) | 7 | 24 | 0 / 0 |
| branch, fresh | OK and warning rows (69) | finished (= dev 28) | 69 | 0 | 7 | 25 | 0 / 0 |

Dev and demo each hold exactly the orphans of the master runs: 22 enterprises and 2 locations without a
unit (statbus_test tmp/rc-imports/orphans-dev-demo.txt).

Logs in statbus_a tmp/gwn5mm/: replay-master-ok.log, replay-master-ok-2nd.log, repair-on-replay-db.log,
replay-after-repair-ok.log, replay-branch-ok.log, replay-branch-all.log. Script: replay.sql.
