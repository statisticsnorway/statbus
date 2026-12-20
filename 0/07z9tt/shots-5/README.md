# Identifier rules: review shots, round 5

New since round 4: on the exemptions page, Add exemption now opens from an [Add] button at the end of the search row. An import cell whose value was exempted now suggests analysing the job again (tvnn99), instead of "Import the row again".
To approve: the [Add] button, and the way from an exempted cell to Analyse again. Taken on commit 7a9b81e01 (feat/07z9tt-exemptions, with feat/tvnn99-analyse-again merged in), slot d, 1440x1000.

## 01 Exemptions page, Add closed

Old Register Number's exemptions: the search, the count and [Add] in one row. No value or reason fields until Add is pressed.

## 02 Exemptions page, Add open

[Add] pressed: Value and Reason open under the row, with Add exemption and Cancel.

## 03 Import cell refused

Job 25 waits for review. 45903 is "Not a valid Old Register Number"; an admin sees "Exempt this value".

## 04 Exempted, Analyse again suggested

"45903 is exempt. Analyse the job again to take it." with an "Analyse again…" button.

## 05 Palette on Analyse again

The button opens the command palette on job 25 with Analyse again highlighted; Enter takes it.

## 06 Job analysed again

The same job, analysed again: both rows OK, 45903 accepted, waiting for review. Nothing was processed.
