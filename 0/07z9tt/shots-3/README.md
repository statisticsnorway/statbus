# Identifier rules: review shots, round 3

Changed since round 2: the stored-values check now says how many values fail and that only the first 50 are listed (shot 02).
The other shots are the same scenes, taken again on commit e3536afc9 (branch feat/07z9tt-exemptions, slot a, 1440x1000).
To approve: Save is the one commit point, messages are short with details behind the (i), and exemptions are visible and removable.

## 01 Short message, details behind the (i)

Tax Identifier test values: 123456789 fails with "the check digit is wrong".
The (i) is open and shows the full rule explanation.

## 02 Save names how many values fail (new)

Look at the line: "43643 stored values fail this rule. The first 50 are listed below; Save exempts all 43643."
The button reads "Save rule and exempt 43643 values".

## 03 Few failing values: no "first 50"

Statistical Identifier: "2 stored values fail this rule. Save exempts all 2." Both values are listed.
The button reads "Save rule and exempt 2 values".

## 04 Type list shows each rule in one line

Tax Identifier: "Digits, exactly 9 · mod11_weights_2_7". Statistical Identifier: its expression.

## 05 Unit page marks an exempt value

Legal unit 1 shows "exempt" under both identifiers.
Hover shows the reason, who recorded it and when, and that a click opens the exemptions.

## 06 Refused edit: short message

Typing 45999 as statistical number: the toast says only what is wrong, with an (i).

## 07 Refused edit: the (i) opened

The explanation opens beside the toast: the value must match ^[A-Z]{2}[0-9]{6}$.

## 08 Remove is refused while a unit still stores the value

Remove on 45901: refused at once, naming legal unit 1 (Cancel 4 unit 1). Correct the value there first.

## 09 After the value is corrected, Remove only marks it

45901 is struck through, "will be removed", with Undo. The button reads "Save and remove 1 exemption".

## 10 After Save, the exemption is gone

Reopened: only 45902 is still exempt.

## 11 Import: refused cell with explanation

Rows 2 and 3 are refused with short messages; the (i) on the Tax Ident cell shows the full explanation.
