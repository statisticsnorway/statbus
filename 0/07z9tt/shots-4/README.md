# Identifier rules: review shots, round 4

New since round 3: each identifier type has its own page instead of a dialog, and its exemptions have their own page with count, search, paging, Add and Remove. An import cell refused by a rule can exempt its value.
Remove on the exemptions page now acts at once, after asking. The mark-then-Save of round 2 (shots 09 and 10 there) is gone.
To approve: the type page, the (?) behind an expression, the exemptions page, and "Exempt this value" in an import. Taken on commit f50193cf9, slot a, 1440x1000.

## 01 Type list

The pencil on a row now opens that type's own page.

## 02 Type page: short message, details behind the (i)

Tax Identifier's page, with the path Admin > External Identifier Types > Tax Identifier.
123456789 fails with "the check digit is wrong"; the (i) is open.

## 03 Save names how many values fail

"43643 stored values fail this rule. The first 50 are listed below; Save exempts all 43643."
The button reads "Save rule and exempt 43643 values".

## 04 Expression with a (?)

Statistical Identifier, custom expression ^[A-Z]{2}[0-9]{6}$. The explanation no longer sits under it; there is a (?) beside it.

## 05 The (?) opened

Four plain lines: start of the value, A-Z exactly 2 times, 0-9 exactly 6 times, end of the value.

## 06 Few failing values

"2 stored values fail this rule. Save exempts all 2." The button reads "Save rule and exempt 2 values".

## 07 Type page links to its exemptions

Top right: "Exemptions (43643)". The saved rule shows as one line.

## 08 Exemptions page: count and paging

"1–50 of 43643 exemptions". Only these 50 come from the database; Previous and Next are at the bottom.

## 09 Search by value

Typing 14000001 shows "1–9 of 9 exemptions".

## 10 Unit page: the exempt mark

Hover on "exempt": the reason, who recorded it and when. "Click to see this exemption."

## 11 The mark opens the exemption

The exemptions page, searched to 45901. Remove is refused at once: legal unit 1 still stores 45901.

## 12 Add exemption refuses a value that passes

NO123456 passes the rule: "Passes the rule; no exemption needed".

## 13 Add exemption for a value not yet stored

45950 is added with its reason. The list now shows 3 exemptions.

## 14 Remove asks first

After legal unit 1's value was corrected: "Remove 45901?" with Remove and Keep.

## 15 After Remove

45901 is gone. 2 exemptions remain.

## 16 Import: "Exempt this value"

Row 2's Stat Ident 45903 is refused. The cell offers "Exempt this value" and asks for a reason.

## 17 Import: the value is exempt

"45903 is exempt. Import the row again to store it." Running the job again is task tvnn99; for now, clone the job with its uploaded rows.
