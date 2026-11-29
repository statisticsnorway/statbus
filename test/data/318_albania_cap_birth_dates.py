#!/usr/bin/env python3
"""Cap birth_date in test/data/318_albania_legal_units.csv at each unit's first valid_from.

The source extract had synthetic birth dates (1 January of invented years up
to 2315, see test/data/README.md). Import refuses a birth date in a later
year than valid_from (test 418), which refused most rows of test 404 and
defeated its purpose: driving an Albania-sized import. This script rewrites
the committed CSV in place, since 318_albania_generate.py cannot be rerun
without the source extract.

Import refuses only a later year, so for each unit (rows sharing tax_ident)
whose birth_date (dd.mm.yyyy) is in a later year than the unit's earliest
valid_from (dd/mm/yyyy), birth_date becomes 1 January of that valid_from
year, written as 01.01.yyyy. Every other cell and the row order stay.
The establishments file has no birth_date column and is not touched.

KEEP_LATER_BIRTH lists the units that keep their later-year birth on purpose,
so test 404 still shows the refusal. They are the first four units, in file
order, whose birth year is later than their first valid_from year:
R131999, Q338911, S422445 and T430286 (one row each). The
script is idempotent: a second run changes nothing.

Run from the repository root:
    python3 test/data/318_albania_cap_birth_dates.py
"""
import csv
import datetime

PATH = "test/data/318_albania_legal_units.csv"
KEEP_LATER_BIRTH = 4


def parse(value, sep):
    try:
        d, m, y = value.split(sep)
        return datetime.date(int(y), int(m), int(d))
    except ValueError:
        return None


with open(PATH, newline="") as f:
    reader = csv.reader(f)
    header = next(reader)
    rows = list(reader)

key = header.index("tax_ident")
vf = header.index("valid_from")
bd = header.index("birth_date")

first_from = {}
for r in rows:
    d = parse(r[vf], "/")
    if r[key] and d and (r[key] not in first_from or d < first_from[r[key]]):
        first_from[r[key]] = d

kept = []
for r in rows:
    b = parse(r[bd], ".")
    u = r[key]
    if u in first_from and b and b.year > first_from[u].year and u not in kept:
        if len(kept) < KEEP_LATER_BIRTH:
            kept.append(u)

for r in rows:
    b = parse(r[bd], ".")
    u = r[key]
    if u in first_from and u not in kept and b and b.year > first_from[u].year:
        r[bd] = "01.01.%04d" % first_from[u].year

with open(PATH, "w", newline="") as f:
    w = csv.writer(f, lineterminator="\n")
    w.writerow(header)
    w.writerows(rows)

print("kept later-year birth:", ", ".join(kept))
