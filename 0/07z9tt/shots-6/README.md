# Identifier rules: review shots, round 6

New since round 5 (request 11, answer 4): an exempted import cell reads "<value> is exempt. Run the Import Analysis again to clear the error.", and the cell reads whether its value is exempt from the database each time its error opens, so it shows the same state however the value was exempted.
Taken on commit 3abcef4a9 (feat/07z9tt-exemptions), slot d, 1440x1000. Job 30 has two values Old Register Number refuses, 45906 and 45907.

## 01 Exempted from the cell

45906 exempted with a reason from its cell: "45906 is exempt. Run the Import Analysis again to clear the error." with "Analyse again…".

## 02 Error closed and reopened

The cell's error closed and opened again: still exempt, not "Exempt this value".

## 03 After a reload

The page reloaded and the cell's error opened: still exempt.

## 04 Exempted on the exemptions page

45907 added on Old Register Number's exemptions page, not from the import.

## 05 Its cell shows it exempt

Back on job 30, 45907's cell shows "45907 is exempt. Run the Import Analysis again to clear the error." with "Analyse again…".
